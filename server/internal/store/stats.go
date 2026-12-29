package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

type StatsBucket struct {
	StartDate string   `json:"start_date"`
	RunCount  int      `json:"run_count"`
	DistanceM float64  `json:"distance_m"`
	MovingMs  int64    `json:"moving_ms"`
	AvgPaceS  *float64 `json:"avg_pace_s"`
}

// Stats は from から to まで（両端を含む）を week・month・year ごとに集計する。
// 日付は走行した土地のもの。記録のない期間も 0 件で返す。
func (s *Store) Stats(ctx context.Context, userID uuid.UUID, unit string, from, to time.Time) ([]StatsBucket, error) {
	rows, err := s.db.Query(ctx, `
		WITH buckets AS (
			SELECT d::date AS first, (d + ('1 ' || $2)::interval)::date AS next
			FROM generate_series(date_trunc($2, $3::date::timestamp), $4::date::timestamp, ('1 ' || $2)::interval) AS d
		)
		SELECT b.first::text, count(r.id), coalesce(sum(r.distance_m), 0), coalesce(sum(r.moving_ms), 0)::bigint,
			sum(r.moving_ms)::float8 / nullif(sum(r.distance_m), 0)
		FROM buckets b
		LEFT JOIN runs r ON r.user_id = $1
			AND r.local_date >= greatest(b.first, $3::date) AND r.local_date < least(b.next, $4::date + 1)
		GROUP BY b.first ORDER BY b.first`, userID, unit, from, to)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowToStructByPos[StatsBucket])
}
