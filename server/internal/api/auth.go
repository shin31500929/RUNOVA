package api

import (
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/auth"
	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

const defaultDisplayName = "ランナー"

type tokens struct {
	AccessToken           string    `json:"access_token"`
	AccessTokenExpiresAt  time.Time `json:"access_token_expires_at"`
	RefreshToken          string    `json:"refresh_token"`
	RefreshTokenExpiresAt time.Time `json:"refresh_token_expires_at"`
}

var displayNameError = run.FieldError{Field: "display_name", Message: "1から50文字にしてください"}

// validDisplayName には、前後の空白を除いた名前を渡す。
func validDisplayName(name string) bool {
	n := utf8.RuneCountInString(name)
	return n >= 1 && n <= 50 && !strings.ContainsRune(name, 0)
}

func (s *Server) issue(session store.Session, refreshToken string) (tokens, error) {
	access, expires, err := s.access.Issue(auth.Identity{UserID: session.UserID, SessionID: session.ID}, time.Now())
	return tokens{access, expires, refreshToken, session.ExpiresAt.UTC()}, err
}

func (s *Server) createSession(c *gin.Context) error {
	var in struct {
		Provider    string  `json:"provider"`
		IDToken     string  `json:"id_token"`
		Nonce       string  `json:"nonce"`
		DisplayName *string `json:"display_name"`
	}
	if err := decode(c, maxSmallBody, &in); err != nil {
		return err
	}
	name := defaultDisplayName
	if in.DisplayName != nil {
		name = strings.TrimSpace(*in.DisplayName)
	}
	var errs []run.FieldError
	if in.Provider != "google" && in.Provider != "apple" {
		errs = append(errs, run.FieldError{Field: "provider", Message: "googleかappleにしてください"})
	}
	if in.IDToken == "" {
		errs = append(errs, run.FieldError{Field: "id_token", Message: "必須です"})
	}
	if utf8.RuneCountInString(in.Nonce) < 16 {
		errs = append(errs, run.FieldError{Field: "nonce", Message: "16文字以上にしてください"})
	}
	if !validDisplayName(name) {
		errs = append(errs, displayNameError)
	}
	if errs != nil {
		return invalid(errs...)
	}
	ctx := c.Request.Context()
	subject, err := s.ids.Verify(ctx, in.Provider, in.IDToken, in.Nonce)
	if err != nil {
		return err
	}
	refresh, hash := auth.NewRefreshToken()
	session, created, err := s.store.Login(ctx, in.Provider, subject, name, hash)
	if err != nil {
		return err
	}
	me, err := s.store.Me(ctx, session.UserID)
	if err != nil {
		return err
	}
	t, err := s.issue(session, refresh)
	if err != nil {
		return err
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(status, gin.H{"tokens": t, "me": me})
	return nil
}

func (s *Server) refreshSession(c *gin.Context) error {
	var in struct {
		RefreshToken string `json:"refresh_token"`
	}
	if err := decode(c, maxSmallBody, &in); err != nil {
		return err
	}
	if in.RefreshToken == "" {
		return invalid(run.FieldError{Field: "refresh_token", Message: "必須です"})
	}
	refresh, hash := auth.NewRefreshToken()
	session, err := s.store.Refresh(c.Request.Context(), auth.HashRefreshToken(in.RefreshToken), hash)
	if err != nil {
		return err
	}
	t, err := s.issue(session, refresh)
	if err != nil {
		return err
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, t)
	return nil
}

func (s *Server) logout(c *gin.Context) error {
	if err := s.store.Logout(c.Request.Context(), identity(c).SessionID); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}

func (s *Server) getMe(c *gin.Context) error {
	me, err := s.store.Me(c.Request.Context(), identity(c).UserID)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, me)
	return nil
}

func (s *Server) updateMe(c *gin.Context) error {
	var in struct {
		DisplayName        run.Nullable[string] `json:"display_name"`
		DefaultTargetPaceS run.Nullable[int32]  `json:"default_target_pace_s"`
	}
	if err := decode(c, maxSmallBody, &in); err != nil {
		return err
	}
	name, pace := in.DisplayName, in.DefaultTargetPaceS
	if !name.Set && !pace.Set {
		return invalid(run.FieldError{Field: "body", Message: "変更する項目を1つ以上送ってください"})
	}
	var errs []run.FieldError
	if name.Set {
		if name.Value != nil {
			*name.Value = strings.TrimSpace(*name.Value)
		}
		if name.Value == nil || !validDisplayName(*name.Value) {
			errs = append(errs, displayNameError)
		}
	}
	if p := pace.Value; p != nil && (*p < 120 || *p > 1800) {
		errs = append(errs, run.FieldError{Field: "default_target_pace_s", Message: "120から1800、未設定に戻すならnullにしてください"})
	}
	if errs != nil {
		return invalid(errs...)
	}
	if err := s.store.UpdateMe(c.Request.Context(), identity(c).UserID, name.Value, pace.Set, pace.Value); err != nil {
		return err
	}
	return s.getMe(c)
}
