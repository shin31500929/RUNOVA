// Package api は api/openapi.yaml の HTTP API を提供する。
package api

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/auth"
	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

const (
	maxSmallBody = 64 << 10
	maxRunBody   = 10 << 20
	identityKey  = "identity"
)

type IDTokenVerifier interface {
	Verify(ctx context.Context, provider, rawToken, nonce string) (subject string, err error)
}

type Server struct {
	store  *store.Store
	ids    IDTokenVerifier
	access *auth.AccessTokens
	log    *slog.Logger
}

func New(st *store.Store, ids IDTokenVerifier, access *auth.AccessTokens, log *slog.Logger) http.Handler {
	s := &Server{store: st, ids: ids, access: access, log: log}
	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.HandleMethodNotAllowed = true
	_ = r.SetTrustedProxies(nil)
	r.Use(s.logRequests, gin.CustomRecoveryWithWriter(io.Discard, func(c *gin.Context, v any) {
		s.log.ErrorContext(c.Request.Context(), "panic", slog.Any("value", v))
		s.fail(c, errors.New("panic"))
	}))
	r.NoRoute(func(c *gin.Context) { s.fail(c, store.ErrNotFound) })
	r.NoMethod(func(c *gin.Context) {
		s.fail(c, newProblem(http.StatusMethodNotAllowed, "invalid_request", "このメソッドは使えません"))
	})
	r.GET("/healthz", s.handle(func(c *gin.Context) error {
		if err := s.store.Ping(c.Request.Context()); err != nil {
			return err
		}
		c.Status(http.StatusNoContent)
		return nil
	}))

	v1 := r.Group("/v1")
	v1.POST("/auth/sessions", s.handle(s.createSession))
	v1.POST("/auth/refresh", s.handle(s.refreshSession))

	v1.POST("/me/deletion", s.authenticateDeletion, s.handle(s.deleteAccount))

	authed := v1.Group("", s.authenticate)
	authed.POST("/auth/logout", s.handle(s.logout))
	authed.GET("/me", s.handle(s.getMe))
	authed.PATCH("/me", s.handle(s.updateMe))
	authed.GET("/me/avatar", s.handle(s.getAvatar))
	authed.PUT("/me/avatar", s.handle(s.putAvatar))
	authed.DELETE("/me/avatar", s.handle(s.deleteAvatar))
	authed.PUT("/me/consents/heart-rate", s.handle(s.grantHeartRateConsent))
	authed.DELETE("/me/consents/heart-rate", s.handle(s.revokeHeartRateConsent))
	authed.GET("/runs", s.handle(s.listRuns))
	authed.PUT("/runs/:run_id", s.handle(s.putRun))
	authed.GET("/runs/:run_id", s.handle(s.getRun))
	authed.GET("/runs/:run_id/series", s.handle(s.getRunSeries))
	authed.DELETE("/runs/:run_id", s.handle(s.deleteRun))
	authed.DELETE("/runs/:run_id/gps", s.handle(s.deleteRunGPS))
	authed.GET("/stats", s.handle(s.getStats))
	authed.GET("/timeline", s.handle(s.getTimeline))
	authed.GET("/me/follows", s.handle(s.getFollows))
	authed.PUT("/me/followers/:user_id", s.handle(s.approveFollower))
	authed.DELETE("/me/followers/:user_id", s.handle(s.removeFollower))
	authed.GET("/users", s.handle(s.searchUsers))
	authed.PUT("/users/:user_id/follow", s.handle(s.follow))
	authed.DELETE("/users/:user_id/follow", s.handle(s.unfollow))
	authed.GET("/users/:user_id/avatar", s.handle(s.getUserAvatar))
	return r
}

func (s *Server) handle(f func(*gin.Context) error) gin.HandlerFunc {
	return func(c *gin.Context) {
		if err := f(c); err != nil {
			s.fail(c, err)
		}
	}
}

func (s *Server) logRequests(c *gin.Context) {
	start := time.Now()
	c.Next()
	s.log.InfoContext(c.Request.Context(), "request",
		slog.String("method", c.Request.Method), slog.String("route", c.FullPath()),
		slog.Int("status", c.Writer.Status()), slog.Duration("took", time.Since(start)))
}

// identify は、セッションが切れていても、トークンが本物なら誰のものかを返す。
func (s *Server) identify(c *gin.Context) (auth.Identity, error) {
	scheme, raw, _ := strings.Cut(c.GetHeader("Authorization"), " ")
	if !strings.EqualFold(scheme, "Bearer") {
		return auth.Identity{}, auth.ErrInvalidAccessToken
	}
	id, err := s.access.Parse(raw)
	if err == nil {
		err = s.store.CheckSession(c.Request.Context(), id.SessionID, id.UserID)
	}
	return id, err
}

func (s *Server) authenticate(c *gin.Context) {
	id, err := s.identify(c)
	if err != nil {
		s.fail(c, err)
		return
	}
	c.Set(identityKey, id)
}

func identity(c *gin.Context) auth.Identity { return c.MustGet(identityKey).(auth.Identity) }

var errTooLarge = newProblem(http.StatusRequestEntityTooLarge, "payload_too_large", "送信データが大きすぎます")

// decode は本文を読み取る。上限は、圧縮された本文と展開後の両方に適用する。
func decode(c *gin.Context, limit int64, v any) error {
	var body io.Reader = http.MaxBytesReader(c.Writer, c.Request.Body, limit)
	switch strings.ToLower(c.GetHeader("Content-Encoding")) {
	case "", "identity":
	case "gzip":
		zr, err := gzip.NewReader(body)
		if err != nil {
			return invalid(run.FieldError{Field: "body", Message: "gzipとして読めません"})
		}
		body = zr
	default:
		return invalid(run.FieldError{Field: "body", Message: "圧縮形式はgzipだけ使えます"})
	}
	data, err := io.ReadAll(io.LimitReader(body, limit+1))
	var tooLarge *http.MaxBytesError
	if errors.As(err, &tooLarge) || int64(len(data)) > limit {
		return errTooLarge
	}
	if err != nil {
		return invalid(run.FieldError{Field: "body", Message: "本文を読み取れません"})
	}
	if err := json.Unmarshal(bytes.TrimSpace(data), v); err != nil {
		field := "body"
		var typeErr *json.UnmarshalTypeError
		if errors.As(err, &typeErr) && typeErr.Field != "" {
			field = typeErr.Field
		}
		return invalid(run.FieldError{Field: field, Message: "JSONの形式か型が正しくありません"})
	}
	return nil
}
