package api

import (
	"bytes"
	"errors"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"

	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

const (
	maxAvatarBody = 2 << 20
	maxAvatarSide = 4096 // 小さなファイルでも、開くと巨大になる画像を断る
)

func (s *Server) getAvatar(c *gin.Context) error {
	return s.sendAvatar(c, identity(c).UserID)
}

func (s *Server) sendAvatar(c *gin.Context, userID uuid.UUID) error {
	avatar, err := s.store.Avatar(c.Request.Context(), userID)
	if err != nil {
		return err
	}
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Data(http.StatusOK, avatar.ContentType, avatar.Data)
	return nil
}

func (s *Server) putAvatar(c *gin.Context) error {
	data, err := io.ReadAll(http.MaxBytesReader(c.Writer, c.Request.Body, maxAvatarBody))
	var tooLarge *http.MaxBytesError
	if errors.As(err, &tooLarge) {
		return errTooLarge
	}
	if err != nil {
		return invalid(run.FieldError{Field: "body", Message: "本文を読み取れません"})
	}
	// 送られた Content-Type は信用せず、中身で判断する
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return invalid(run.FieldError{Field: "body", Message: "JPEGかPNGの画像を送ってください"})
	}
	if config.Width < 1 || config.Height < 1 || config.Width > maxAvatarSide || config.Height > maxAvatarSide {
		return invalid(run.FieldError{Field: "body", Message: "画像の縦と横は4096ピクセルまでです"})
	}
	if err := s.store.SetAvatar(c.Request.Context(), identity(c).UserID, &store.Avatar{ContentType: "image/" + format, Data: data}); err != nil {
		return err
	}
	return s.getMe(c)
}

func (s *Server) deleteAvatar(c *gin.Context) error {
	if err := s.store.SetAvatar(c.Request.Context(), identity(c).UserID, nil); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}
