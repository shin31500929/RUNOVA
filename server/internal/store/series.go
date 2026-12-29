package store

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

// Series は 1 走行の時系列データを返す。ない項目は nil になる。
func (s *Store) Series(ctx context.Context, userID, runID uuid.UUID) (out run.Series, err error) {
	// 途中で記録が更新されても、新旧の版が混ざらないようにする
	opts := pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly}
	err = pgx.BeginTxFunc(ctx, s.db, opts, func(tx pgx.Tx) error {
		var exists bool
		err := tx.QueryRow(ctx, `SELECT true FROM runs WHERE id = $1 AND user_id = $2`, runID, userID).Scan(&exists)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrNotFound
		}
		if err != nil {
			return err
		}
		rows, err := tx.Query(ctx, `
			SELECT g.segment_no, g.source_device, g.is_filled, p.ms, p.lat, p.lon, p.alt, g.accuracy_m
			FROM gps_segments g CROSS JOIN LATERAL (
				SELECT array_agg(round(ST_M(geom) * 1000)::int ORDER BY d.path[1]) AS ms,
					array_agg(ST_Y(geom) ORDER BY d.path[1]) AS lat,
					array_agg(ST_X(geom) ORDER BY d.path[1]) AS lon,
					array_agg(ST_Z(geom) ORDER BY d.path[1]) AS alt
				FROM ST_DumpPoints(g.path) AS d
			) p
			WHERE g.run_id = $1 ORDER BY g.segment_no`, runID)
		if err != nil {
			return err
		}
		segments, err := pgx.CollectRows(rows, pgx.RowToStructByPos[run.GPSSegment])
		if err != nil {
			return err
		}
		if len(segments) > 0 {
			out.GPS = segments
		}
		if out.Cadence, err = optionalRow[run.Cadence](ctx, tx, `SELECT elapsed_ms, spm FROM cadence_series WHERE run_id = $1`, runID); err != nil {
			return err
		}
		out.HeartRate, err = optionalRow[run.HeartRate](ctx, tx, `SELECT elapsed_ms, bpm FROM heart_rate_series WHERE run_id = $1`, runID)
		return err
	})
	return out, err
}

func optionalRow[T any](ctx context.Context, tx pgx.Tx, query string, args ...any) (*T, error) {
	rows, err := tx.Query(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	v, err := pgx.CollectExactlyOneRow(rows, pgx.RowToAddrOfStructByPos[T])
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	return v, err
}
