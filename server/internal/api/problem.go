package api

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/auth"
	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

// problem は RFC 9457 のエラー応答。端末は code で処理を分ける。
type problem struct {
	Title           string           `json:"title"`
	Status          int              `json:"status"`
	Code            string           `json:"code"`
	Detail          string           `json:"detail,omitempty"`
	CurrentRevision int32            `json:"current_revision,omitempty"`
	Errors          []run.FieldError `json:"errors,omitempty"`
}

func (p *problem) Error() string { return p.Code }

func newProblem(status int, code, title string) *problem {
	return &problem{Status: status, Code: code, Title: title}
}

func invalid(fields ...run.FieldError) *problem {
	p := newProblem(http.StatusBadRequest, "invalid_request", "入力が正しくありません")
	p.Errors = fields
	return p
}

func toProblem(err error) *problem {
	var p *problem
	var stale *store.StaleRevisionError
	switch {
	case errors.As(err, &p):
		return p
	case errors.As(err, &stale):
		p = newProblem(http.StatusConflict, "stale_revision", "サーバーに新しい版があります")
		p.CurrentRevision = stale.Current
		return p
	case errors.Is(err, auth.ErrInvalidIDToken):
		return newProblem(http.StatusUnauthorized, "invalid_id_token", "ログイン情報を確認できませんでした")
	case errors.Is(err, auth.ErrInvalidAccessToken):
		return newProblem(http.StatusUnauthorized, "invalid_token", "アクセストークンが無効です")
	case errors.Is(err, store.ErrSessionRevoked):
		return newProblem(http.StatusUnauthorized, "session_revoked", "もう一度ログインしてください")
	case errors.Is(err, store.ErrNotFound):
		return newProblem(http.StatusNotFound, "not_found", "見つかりません")
	case errors.Is(err, store.ErrRunDeleted):
		return newProblem(http.StatusGone, "run_deleted", "この走行は削除されています")
	case errors.Is(err, store.ErrRunIDUnavailable):
		return newProblem(http.StatusConflict, "run_id_unavailable", "この走行IDは使えません")
	case errors.Is(err, store.ErrInvalidData):
		return invalid()
	}
	return newProblem(http.StatusInternalServerError, "internal_error", "サーバーでエラーが起きました")
}

func (s *Server) fail(c *gin.Context, err error) {
	p := toProblem(err)
	// 端末の不具合や設定ミスを追えるよう原因を残す。本文やトークンは記録しない
	if p.Status >= 500 {
		s.log.ErrorContext(c.Request.Context(), "request failed", slog.String("route", c.FullPath()), slog.Any("error", err))
	} else if errors.Is(err, auth.ErrInvalidIDToken) || errors.Is(err, store.ErrInvalidData) {
		s.log.WarnContext(c.Request.Context(), "request rejected", slog.String("route", c.FullPath()), slog.Any("error", err))
	}
	body, _ := json.Marshal(p)
	c.Abort()
	c.Data(p.Status, "application/problem+json", body)
}
