package api

import (
	"net/http"

	"github.com/gin-gonic/gin"
)

func (s *Server) getTimeline(c *gin.Context) error {
	after, limit, err := page(c, 20, 50)
	if err != nil {
		return err
	}
	items, next, err := s.store.Timeline(c.Request.Context(), identity(c).UserID, after, limit)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "next_cursor": encodeCursor(next)})
	return nil
}

// getUserAvatar は、ほかの利用者の画像を返す。
func (s *Server) getUserAvatar(c *gin.Context) error {
	id, err := userID(c)
	if err != nil {
		return err
	}
	return s.sendAvatar(c, id)
}
