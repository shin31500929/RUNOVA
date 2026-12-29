package api

import (
	"net/http"
	"time"

	"github.com/gin-gonic/gin"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

const maxBuckets = 200

func (s *Server) getStats(c *gin.Context) error {
	unit := c.Query("unit")
	var errs []run.FieldError
	if unit != "week" && unit != "month" && unit != "year" {
		errs = append(errs, run.FieldError{Field: "unit", Message: "week、month、yearのどれかにしてください"})
	}
	date := func(name string) time.Time {
		t, err := time.Parse(time.DateOnly, c.Query(name))
		if err != nil || t.Year() < 1900 || t.Year() > 2999 {
			errs = append(errs, run.FieldError{Field: name, Message: "1900年から2999年までのYYYY-MM-DDにしてください"})
		}
		return t
	}
	from, to := date("from"), date("to")
	if errs != nil {
		return invalid(errs...)
	}
	if to.Before(from) {
		return invalid(run.FieldError{Field: "to", Message: "from以降にしてください"})
	}
	if countBuckets(unit, from, to) > maxBuckets {
		return invalid(run.FieldError{Field: "to", Message: "一度に取得できるのは200期間までです"})
	}
	buckets, err := s.store.Stats(c.Request.Context(), identity(c).UserID, unit, from, to)
	if err != nil {
		return err
	}
	c.JSON(http.StatusOK, gin.H{"buckets": buckets})
	return nil
}

func countBuckets(unit string, from, to time.Time) int {
	years := to.Year() - from.Year()
	switch unit {
	case "year":
		return years + 1
	case "month":
		return years*12 + int(to.Month()) - int(from.Month()) + 1
	}
	monday := func(t time.Time) time.Time { return t.AddDate(0, 0, -(int(t.Weekday())+6)%7) }
	return int(monday(to).Sub(monday(from)).Hours()/(24*7)) + 1
}
