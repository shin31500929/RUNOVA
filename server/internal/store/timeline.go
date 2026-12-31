package store

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/shin31500929/RUNOVA/server/internal/run"
)

// Post は、フォロワーにも見せる走行。心拍数は健康情報なので、どんな形でも含めない。
type Post struct {
	RunID      uuid.UUID     `json:"run_id"`
	User       Author        `json:"user"`
	StartedAt  time.Time     `json:"started_at"`
	TimeZone   string        `json:"time_zone"`
	DistanceM  float64       `json:"distance_m"`
	MovingMs   int32         `json:"moving_ms"`
	AvgPaceS   *float64      `json:"avg_pace_s"`
	ScoreTotal *int32        `json:"score_total"`
	Route      [][]run.Point `json:"route"` // 本人の投稿だけは全体。ほかの人の投稿では、出発地と到着地のまわりを含めない。見せる部分がなければ null
}

// Timeline は、自分と、フォローを承認してくれた人の走行を新しい順に最大 limit 件と、続きがあるときはその位置を返す。
// 投稿は別に保存せず、走行の記録から作る。記録を消せば投稿も消え、GPS ログを消せばルートも消える。
func (s *Store) Timeline(ctx context.Context, userID uuid.UUID, after *Cursor, limit int) (posts []Post, next *Cursor, err error) {
	var at *time.Time
	var id *uuid.UUID
	if after != nil {
		at, id = &after.StartedAt, &after.ID
	}
	// 途中で GPS ログが消されても、記録とルートの組が食い違わないようにする
	opts := pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly}
	err = pgx.BeginTxFunc(ctx, s.db, opts, func(tx pgx.Tx) error {
		rows, err := tx.Query(ctx, `
			SELECT r.id, `+authorColumns+`,
				r.started_at, r.time_zone, r.distance_m, r.moving_ms, r.avg_pace_s, s.total::int
			FROM runs r JOIN users u ON u.id = r.user_id LEFT JOIN run_scores s ON s.run_id = r.id
			WHERE (r.user_id = $1 OR r.user_id IN (SELECT followee_id FROM follows WHERE follower_id = $1 AND approved_at IS NOT NULL))
				AND ($2::timestamptz IS NULL OR (r.started_at, r.id) < ($2, $3::uuid))
			ORDER BY r.started_at DESC, r.id DESC LIMIT $4`, userID, at, id, limit+1)
		if err != nil {
			return err
		}
		posts, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (p Post, err error) {
			err = row.Scan(&p.RunID, &p.User.ID, &p.User.DisplayName, &p.User.AvatarURL,
				&p.StartedAt, &p.TimeZone, &p.DistanceM, &p.MovingMs, &p.AvgPaceS, &p.ScoreTotal)
			p.StartedAt = p.StartedAt.UTC()
			return p, err
		})
		if err != nil {
			return err
		}
		if len(posts) > limit {
			posts = posts[:limit]
			next = &Cursor{posts[limit-1].StartedAt, posts[limit-1].RunID}
		}
		return addRoutes(ctx, tx, userID, posts)
	})
	return posts, next, err
}

func addRoutes(ctx context.Context, tx pgx.Tx, viewerID uuid.UUID, posts []Post) error {
	ids := make([]uuid.UUID, len(posts))
	for i, p := range posts {
		ids[i] = p.RunID
	}
	rows, err := tx.Query(ctx, `
		SELECT g.run_id, p.lat, p.lon
		FROM gps_segments g CROSS JOIN LATERAL (
			SELECT array_agg(ST_Y(geom) ORDER BY d.path[1]) AS lat, array_agg(ST_X(geom) ORDER BY d.path[1]) AS lon
			FROM ST_DumpPoints(g.path) AS d
		) p
		WHERE g.run_id = ANY($1) ORDER BY g.run_id, g.segment_no`, ids)
	if err != nil {
		return err
	}
	segments := map[uuid.UUID][][]run.Point{}
	var id uuid.UUID
	var lat, lon []float64
	_, err = pgx.ForEachRow(rows, []any{&id, &lat, &lon}, func() error {
		points := make([]run.Point, len(lat))
		for i := range lat {
			points[i] = run.Point{lat[i], lon[i]}
		}
		segments[id] = append(segments[id], points)
		return nil
	})
	for i := range posts {
		if posts[i].User.ID == viewerID {
			posts[i].Route = run.OwnRoute(segments[posts[i].RunID])
		} else {
			posts[i].Route = run.PublicRoute(segments[posts[i].RunID])
		}
	}
	return err
}
