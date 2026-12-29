package api

import (
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log/slog"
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

// getRunSeries の応答は長い走行で数百KBになるため、端末が対応していれば圧縮する。
func (s *Server) getRunSeries(c *gin.Context) error {
	id, err := runID(c)
	if err != nil {
		return err
	}
	series, err := s.store.Series(c.Request.Context(), identity(c).UserID, id)
	if err != nil {
		return err
	}
	body, err := json.Marshal(series)
	if err != nil {
		return err
	}
	c.Header("Vary", "Accept-Encoding")
	c.Header("Content-Type", "application/json; charset=utf-8")
	if !strings.Contains(c.GetHeader("Accept-Encoding"), "gzip") {
		_, err = c.Writer.Write(body)
	} else {
		c.Header("Content-Encoding", "gzip")
		zw := gzip.NewWriter(c.Writer)
		_, err = zw.Write(body)
		err = errors.Join(err, zw.Close())
	}
	if err != nil { // 応答を送り始めた後なので、エラー応答には変えられない
		s.log.WarnContext(c.Request.Context(), "response interrupted", slog.Any("error", err))
	}
	return nil
}
