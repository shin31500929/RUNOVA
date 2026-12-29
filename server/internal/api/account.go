package api

import (
	"errors"
	"log/slog"
	"net/http"
	"slices"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

// authenticateDeletion は、削除できたのに応答を受け取れなかった端末からの再送にも 204 を返す。
func (s *Server) authenticateDeletion(c *gin.Context) {
	id, err := s.identify(c)
	if errors.Is(err, store.ErrSessionRevoked) {
		exists, existsErr := s.store.UserExists(c.Request.Context(), id.UserID)
		if existsErr == nil && !exists {
			c.AbortWithStatus(http.StatusNoContent)
			return
		}
		if existsErr != nil {
			err = existsErr
		}
	}
	if err != nil {
		s.fail(c, err)
		return
	}
	c.Set(identityKey, id)
}

func (s *Server) deleteAccount(c *gin.Context) error {
	var in struct {
		Confirm                bool   `json:"confirm"`
		AppleAuthorizationCode string `json:"apple_authorization_code"`
	}
	if err := decode(c, maxSmallBody, &in); err != nil {
		return err
	}
	if !in.Confirm {
		return invalid(run.FieldError{Field: "confirm", Message: "削除するにはtrueを送ってください"})
	}
	ctx, userID := c.Request.Context(), identity(c).UserID
	me, err := s.store.Me(ctx, userID)
	if err != nil {
		return err
	}
	usesApple := slices.Contains(me.Identities, "apple")
	if usesApple && in.AppleAuthorizationCode == "" {
		return invalid(run.FieldError{Field: "apple_authorization_code", Message: "Appleでログインできるアカウントでは必須です"})
	}
	if err := s.store.DeleteAccount(ctx, userID); err != nil {
		return err
	}
	if usesApple {
		// Apple 側の連携解除は、Apple でのログインをアプリに入れるときに実装する
		s.log.WarnContext(ctx, "apple token was not revoked", slog.String("route", c.FullPath()))
	}
	c.Status(http.StatusNoContent)
	return nil
}
