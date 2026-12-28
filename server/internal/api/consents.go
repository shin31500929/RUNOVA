package api

import (
	"net/http"
	"unicode/utf8"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

func (s *Server) grantHeartRateConsent(c *gin.Context) error {
	var in struct {
		PolicyVersion string `json:"policy_version"`
	}
	if err := decode(c, maxSmallBody, &in); err != nil {
		return err
	}
	if n := utf8.RuneCountInString(in.PolicyVersion); n < 1 || n > 50 {
		return invalid(run.FieldError{Field: "policy_version", Message: "1から50文字にしてください"})
	}
	consent, err := s.store.GrantHeartRateConsent(c.Request.Context(), identity(c).UserID, in.PolicyVersion)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, consent)
	return nil
}

func (s *Server) revokeHeartRateConsent(c *gin.Context) error {
	if err := s.store.RevokeHeartRateConsent(c.Request.Context(), identity(c).UserID); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}
