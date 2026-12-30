package api

import (
	"net/http"
	"strings"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

const maxSearchResults = 30

func userID(c *gin.Context) (uuid.UUID, error) {
	raw := c.Param("user_id")
	id, err := uuid.Parse(raw)
	if err != nil || len(raw) != 36 {
		return uuid.Nil, invalid(run.FieldError{Field: "user_id", Message: "UUIDにしてください"})
	}
	return id, nil
}

func (s *Server) searchUsers(c *gin.Context) error {
	query := strings.TrimSpace(c.Query("q"))
	if n := utf8.RuneCountInString(query); n < 1 || n > 50 || !utf8.ValidString(query) || strings.ContainsRune(query, 0) {
		return invalid(run.FieldError{Field: "q", Message: "1から50文字にしてください"})
	}
	items, err := s.store.SearchUsers(c.Request.Context(), identity(c).UserID, query, maxSearchResults)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
	return nil
}

func (s *Server) getFollows(c *gin.Context) error {
	follows, err := s.store.Follows(c.Request.Context(), identity(c).UserID)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, follows)
	return nil
}

func (s *Server) follow(c *gin.Context) error {
	id, err := userID(c)
	if err != nil {
		return err
	}
	if id == identity(c).UserID {
		return invalid(run.FieldError{Field: "user_id", Message: "自分はフォローできません"})
	}
	status, err := s.store.RequestFollow(c.Request.Context(), identity(c).UserID, id)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, gin.H{"follow_status": status})
	return nil
}

func (s *Server) unfollow(c *gin.Context) error {
	id, err := userID(c)
	if err != nil {
		return err
	}
	if err := s.store.RemoveFollow(c.Request.Context(), identity(c).UserID, id); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}

func (s *Server) approveFollower(c *gin.Context) error {
	id, err := userID(c)
	if err != nil {
		return err
	}
	if err := s.store.ApproveFollow(c.Request.Context(), id, identity(c).UserID); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}

// removeFollower は、申請を断るか、フォロワーを外す。
func (s *Server) removeFollower(c *gin.Context) error {
	id, err := userID(c)
	if err != nil {
		return err
	}
	if err := s.store.RemoveFollow(c.Request.Context(), id, identity(c).UserID); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}
