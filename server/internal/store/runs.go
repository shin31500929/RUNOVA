package store

import (
	"context"
	"errors"
	"math"
	"slices"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

// PutRun は記録全体を 1 つのトランザクションで保存する。同じ revision の再送では何も変えない。
func (s *Store) PutRun(ctx context.Context, userID, runID uuid.UUID, u *run.Upload) (run.UploadResult, error) {
	res := run.UploadResult{RunID: runID, Revision: u.Revision, Skipped: []run.Skipped{}}
	err := pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		// 同意の撤回と互いに待ち合わないよう、最初に同意の行をロックする
		consented := false
		if u.HeartRate.Value != nil {
			var err error
			if consented, err = lockHeartRateConsent(ctx, tx, userID); err != nil {
				return err
			}
		}
		var gpsDeletedAt *time.Time
		err := tx.QueryRow(ctx, `
			INSERT INTO runs (id, user_id, revision, primary_device, started_at, ended_at, time_zone,
				distance_m, moving_ms, goal_type, goal_distance_m, goal_duration_s, target_pace_s, end_reason)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14)
			ON CONFLICT (id) DO UPDATE SET
				revision = excluded.revision, primary_device = excluded.primary_device,
				started_at = excluded.started_at, ended_at = excluded.ended_at, time_zone = excluded.time_zone,
				distance_m = excluded.distance_m, moving_ms = excluded.moving_ms,
				goal_type = excluded.goal_type, goal_distance_m = excluded.goal_distance_m,
				goal_duration_s = excluded.goal_duration_s, target_pace_s = excluded.target_pace_s,
				end_reason = excluded.end_reason
			WHERE runs.user_id = excluded.user_id AND runs.revision < excluded.revision
			RETURNING xmax = 0, gps_deleted_at`, // xmax = 0 は新規の行
			runID, userID, u.Revision, u.PrimaryDevice, u.StartedAt, u.EndedAt, u.TimeZone,
			*u.DistanceM, *u.MovingMs, u.Goal.Type, u.Goal.DistanceM, u.Goal.DurationS, u.Goal.TargetPaceS, u.EndReason).
			Scan(&res.Created, &gpsDeletedAt)
		if errors.Is(err, pgx.ErrNoRows) {
			return explainUnchanged(ctx, tx, userID, runID, u, &res)
		}
		if err != nil {
			return err
		}
		if u.GPS.Value != nil && gpsDeletedAt != nil {
			res.Skipped = append(res.Skipped, run.Skipped{Field: "gps", Reason: "gps_deleted"})
		}
		if u.HeartRate.Value != nil && !consented {
			res.Skipped = append(res.Skipped, run.Skipped{Field: "heart_rate", Reason: "consent_required"})
		}
		return replaceChildren(ctx, tx, runID, u, gpsDeletedAt == nil, consented)
	})
	return res, translate(err)
}

// explainUnchanged は、保存しなかった理由を調べる。
func explainUnchanged(ctx context.Context, tx pgx.Tx, userID, runID uuid.UUID, u *run.Upload, res *run.UploadResult) error {
	var owner uuid.UUID
	var current int32
	var gpsDeleted, hasHeartRate bool
	err := tx.QueryRow(ctx, `
		SELECT user_id, revision, gps_deleted_at IS NOT NULL,
			EXISTS (SELECT 1 FROM heart_rate_series WHERE run_id = runs.id)
		FROM runs WHERE id = $1`, runID).Scan(&owner, &current, &gpsDeleted, &hasHeartRate)
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		return ErrRunDeleted
	case err != nil:
		return err
	case owner != userID:
		return ErrRunIDUnavailable
	case current > u.Revision:
		return &StaleRevisionError{Current: current}
	}
	if u.GPS.Value != nil && gpsDeleted {
		res.Skipped = append(res.Skipped, run.Skipped{Field: "gps", Reason: "gps_deleted"})
	}
	if u.HeartRate.Value != nil && !hasHeartRate {
		res.Skipped = append(res.Skipped, run.Skipped{Field: "heart_rate", Reason: "consent_required"})
	}
	return nil
}

func replaceChildren(ctx context.Context, tx pgx.Tx, runID uuid.UUID, u *run.Upload, saveGPS, saveHeartRate bool) error {
	b := &pgx.Batch{}
	for _, table := range []string{"run_splits", "run_scores", "gps_segments", "cadence_series", "heart_rate_series"} {
		b.Queue(`DELETE FROM `+table+` WHERE run_id = $1`, runID)
	}
	for _, s := range u.Splits {
		b.Queue(`INSERT INTO run_splits (run_id, split_no, distance_m, moving_ms, is_valid) VALUES ($1, $2, $3, $4, $5)`,
			runID, s.SplitNo, s.DistanceM, s.MovingMs, *s.IsValid)
	}
	if s := u.Score.Value; s != nil {
		b.Queue(`
			INSERT INTO run_scores (run_id, formula_version, pace_points, stability_points, goal_points, total)
			VALUES ($1, $2, $3::float8, $4::float8, $5::float8, $6)`,
			runID, s.FormulaVersion, *s.PacePoints, s.StabilityPoints.Value, *s.GoalPoints, *s.Total)
	}
	if u.GPS.Value != nil && saveGPS {
		for _, g := range *u.GPS.Value {
			b.Queue(`
				INSERT INTO gps_segments (run_id, segment_no, source_device, is_filled, path, accuracy_m)
				SELECT $1, $2, $3, $4,
					ST_SetSRID(ST_MakeLine(array_agg(ST_MakePoint(lon, lat, alt, ms / 1000.0) ORDER BY n)), 4326),
					array_agg(acc::real ORDER BY n)
				FROM unnest($5::float8[], $6::float8[], $7::float8[], $8::int[], $9::float8[])
					WITH ORDINALITY AS p (lon, lat, alt, ms, acc, n)`,
				runID, g.SegmentNo, g.SourceDevice, *g.IsFilled, g.Lon, g.Lat, g.AltitudeM, g.ElapsedMs, g.AccuracyM)
		}
	}
	if c := u.Cadence.Value; c != nil {
		b.Queue(`INSERT INTO cadence_series (run_id, elapsed_ms, spm) VALUES ($1, $2, $3::float8[]::real[])`, runID, c.ElapsedMs, c.SPM)
	}
	if h := u.HeartRate.Value; h != nil && saveHeartRate {
		sum := 0
		for _, v := range h.BPM {
			sum += int(v)
		}
		avg := int16(math.Round(float64(sum) / float64(len(h.BPM))))
		b.Queue(`INSERT INTO heart_rate_series (run_id, elapsed_ms, bpm, avg_bpm, max_bpm) VALUES ($1, $2, $3, $4, $5)`,
			runID, h.ElapsedMs, h.BPM, avg, slices.Max(h.BPM))
	}
	return tx.SendBatch(ctx, b).Close()
}

// Cursor は一覧の続きの位置。
type Cursor struct {
	StartedAt time.Time
	ID        uuid.UUID
}

const summaryColumns = `
	r.id, r.local_date::text, r.avg_pace_s, r.revision, r.primary_device, r.started_at, r.ended_at, r.time_zone,
	r.distance_m, r.moving_ms, r.goal_type, r.goal_distance_m, r.goal_duration_s, r.target_pace_s, r.end_reason,
	s.formula_version, s.pace_points::float8, s.stability_points::float8, s.goal_points::float8, s.total::int`

func scanSummary(row pgx.Row, extra ...any) (run.Summary, error) {
	var r run.Summary
	var score run.Score
	var version *int32
	var stability *float64
	err := row.Scan(append([]any{
		&r.ID, &r.LocalDate, &r.AvgPaceS, &r.Revision, &r.PrimaryDevice, &r.StartedAt, &r.EndedAt, &r.TimeZone,
		&r.DistanceM, &r.MovingMs, &r.Goal.Type, &r.Goal.DistanceM, &r.Goal.DurationS, &r.Goal.TargetPaceS, &r.EndReason,
		&version, &score.PacePoints, &stability, &score.GoalPoints, &score.Total}, extra...)...)
	if err != nil {
		return r, err
	}
	r.StartedAt, r.EndedAt = r.StartedAt.UTC(), r.EndedAt.UTC()
	r.Score = run.Some[run.Score](nil)
	if version != nil {
		score.FormulaVersion = *version
		score.StabilityPoints = run.Some(stability)
		r.Score = run.Some(&score)
	}
	return r, nil
}

// ListRuns は新しい順に最大 limit 件と、続きがあるときはその位置を返す。
func (s *Store) ListRuns(ctx context.Context, userID uuid.UUID, after *Cursor, limit int) ([]run.Summary, *Cursor, error) {
	var at *time.Time
	var id *uuid.UUID
	if after != nil {
		at, id = &after.StartedAt, &after.ID
	}
	rows, err := s.db.Query(ctx, `
		SELECT `+summaryColumns+`
		FROM runs r LEFT JOIN run_scores s ON s.run_id = r.id
		WHERE r.user_id = $1 AND ($2::timestamptz IS NULL OR (r.started_at, r.id) < ($2, $3::uuid))
		ORDER BY r.started_at DESC, r.id DESC LIMIT $4`, userID, at, id, limit+1)
	if err != nil {
		return nil, nil, err
	}
	items, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (run.Summary, error) { return scanSummary(row) })
	if err != nil {
		return nil, nil, err
	}
	if len(items) <= limit {
		return items, nil, nil
	}
	last := items[limit-1]
	return items[:limit], &Cursor{last.StartedAt, last.ID}, nil
}

func (s *Store) GetRun(ctx context.Context, userID, runID uuid.UUID) (run.Detail, error) {
	var d run.Detail
	summary, err := scanSummary(s.db.QueryRow(ctx, `
		SELECT `+summaryColumns+`, h.avg_bpm, h.max_bpm, r.gps_deleted_at
		FROM runs r
		LEFT JOIN run_scores s ON s.run_id = r.id
		LEFT JOIN heart_rate_series h ON h.run_id = r.id
		WHERE r.id = $1 AND r.user_id = $2`, runID, userID), &d.AvgBPM, &d.MaxBPM, &d.GPSDeletedAt)
	if errors.Is(err, pgx.ErrNoRows) {
		return d, ErrNotFound
	}
	if err != nil {
		return d, err
	}
	d.Summary = summary
	if d.GPSDeletedAt != nil {
		*d.GPSDeletedAt = d.GPSDeletedAt.UTC()
	}
	rows, err := s.db.Query(ctx, `
		SELECT split_no, distance_m, moving_ms, is_valid FROM run_splits WHERE run_id = $1 ORDER BY split_no`, runID)
	if err != nil {
		return d, err
	}
	d.Splits, err = pgx.CollectRows(rows, pgx.RowToStructByPos[run.Split])
	return d, err
}

// DeleteRun は記録を完全に消す。削除済みの自分の走行なら成功とみなす。
func (s *Store) DeleteRun(ctx context.Context, userID, runID uuid.UUID) error {
	tag, err := s.db.Exec(ctx, `DELETE FROM runs WHERE id = $1 AND user_id = $2`, runID, userID)
	if err != nil || tag.RowsAffected() > 0 {
		return err
	}
	return s.requireRow(ctx, `SELECT EXISTS (SELECT 1 FROM deleted_runs WHERE run_id = $1 AND user_id = $2)`, runID, userID)
}

// DeleteRunGPS は GPS ログだけを消す。行の削除と以後の保存拒否は DB のトリガーが行う。
func (s *Store) DeleteRunGPS(ctx context.Context, userID, runID uuid.UUID) error {
	tag, err := s.db.Exec(ctx, `
		UPDATE runs SET gps_deleted_at = now()
		WHERE id = $1 AND user_id = $2 AND gps_deleted_at IS NULL`, runID, userID)
	if err != nil || tag.RowsAffected() > 0 {
		return err
	}
	return s.requireRow(ctx, `SELECT EXISTS (SELECT 1 FROM runs WHERE id = $1 AND user_id = $2)`, runID, userID)
}

func (s *Store) requireRow(ctx context.Context, query string, args ...any) error {
	var ok bool
	err := s.db.QueryRow(ctx, query, args...).Scan(&ok)
	if err == nil && !ok {
		err = ErrNotFound
	}
	return err
}
