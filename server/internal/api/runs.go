package api

import (
	"encoding/base64"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"

	"github.com/shin31500929/RUNOVA/server/internal/run"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

func runID(c *gin.Context) (uuid.UUID, error) {
	raw := c.Param("run_id")
	id, err := uuid.Parse(raw)
	if err != nil || len(raw) != 36 { // 波かっこ付きなどの別表記は受け付けない
		return uuid.Nil, invalid(run.FieldError{Field: "run_id", Message: "UUIDにしてください"})
	}
	return id, nil
}

func (s *Server) putRun(c *gin.Context) error {
	id, err := runID(c)
	if err != nil {
		return err
	}
	var in run.Upload
	if err := decode(c, maxRunBody, &in); err != nil {
		return err
	}
	if errs := in.Validate(); errs != nil {
		return invalid(errs[:min(len(errs), 50)]...)
	}
	res, err := s.store.PutRun(c.Request.Context(), identity(c).UserID, id, &in)
	if err != nil {
		return err
	}
	status := http.StatusOK
	if res.Created {
		status = http.StatusCreated
	}
	c.JSON(status, res)
	return nil
}

func (s *Server) getRun(c *gin.Context) error {
	id, err := runID(c)
	if err != nil {
		return err
	}
	d, err := s.store.GetRun(c.Request.Context(), identity(c).UserID, id)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, d)
	return nil
}

func (s *Server) listRuns(c *gin.Context) error {
	limit := 30
	if raw, ok := c.GetQuery("limit"); ok {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 100 {
			return invalid(run.FieldError{Field: "limit", Message: "1から100にしてください"})
		}
		limit = n
	}
	var after *store.Cursor
	if raw, ok := c.GetQuery("cursor"); ok {
		if after = decodeCursor(raw); after == nil {
			return invalid(run.FieldError{Field: "cursor", Message: "前回のnext_cursorを送ってください"})
		}
	}
	items, next, err := s.store.ListRuns(c.Request.Context(), identity(c).UserID, after, limit)
	if err != nil {
		return err
	}
	var cursor *string
	if next != nil {
		v := base64.RawURLEncoding.EncodeToString([]byte(next.StartedAt.Format(time.RFC3339Nano) + "|" + next.ID.String()))
		cursor = &v
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "next_cursor": cursor})
	return nil
}

func decodeCursor(raw string) *store.Cursor {
	b, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return nil
	}
	at, id, _ := strings.Cut(string(b), "|")
	t, err1 := time.Parse(time.RFC3339Nano, at)
	u, err2 := uuid.Parse(id)
	if err1 != nil || err2 != nil {
		return nil
	}
	return &store.Cursor{StartedAt: t, ID: u}
}

func (s *Server) deleteRun(c *gin.Context) error {
	id, err := runID(c)
	if err != nil {
		return err
	}
	if err := s.store.DeleteRun(c.Request.Context(), identity(c).UserID, id); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}

func (s *Server) deleteRunGPS(c *gin.Context) error {
	id, err := runID(c)
	if err != nil {
		return err
	}
	if err := s.store.DeleteRunGPS(c.Request.Context(), identity(c).UserID, id); err != nil {
		return err
	}
	c.Status(http.StatusNoContent)
	return nil
}
