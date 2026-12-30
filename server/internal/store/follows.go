package store

import (
	"context"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

type Author struct {
	ID          uuid.UUID `json:"id"`
	DisplayName string    `json:"display_name"`
	AvatarURL   *string   `json:"avatar_url"` // 画像を変えるたびに変わる。画像がなければ null
}

const authorColumns = `u.id, u.display_name, '/v1/users/' || u.id || '/avatar?v=' || u.avatar_key`

// Person は、ほかの利用者と、その人への自分のフォローの状態。
type Person struct {
	Author
	FollowStatus string `json:"follow_status"` // none, requested, following
}

// Follows は、自分とほかの利用者のつながり。どれも新しい順。
type Follows struct {
	Requests  []Person `json:"requests"` // 自分への、まだ承認していない申請
	Followers []Person `json:"followers"`
	Following []Person `json:"following"`
}

// personColumns は、$1 を自分の ID、mine を自分からのフォローの行とみなす。
const personColumns = authorColumns + `,
	CASE WHEN mine.follower_id IS NULL THEN 'none' WHEN mine.approved_at IS NULL THEN 'requested' ELSE 'following' END`

const joinMine = ` LEFT JOIN follows mine ON mine.follower_id = $1 AND mine.followee_id = u.id `

func scanPerson(row pgx.CollectableRow) (p Person, err error) {
	err = row.Scan(&p.ID, &p.DisplayName, &p.AvatarURL, &p.FollowStatus)
	return p, err
}

// SearchUsers は、表示名に query を含む自分以外の利用者を返す。
func (s *Store) SearchUsers(ctx context.Context, userID uuid.UUID, query string, limit int) ([]Person, error) {
	pattern := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(query)
	rows, err := s.db.Query(ctx, `SELECT `+personColumns+` FROM users u`+joinMine+`
		WHERE u.id <> $1 AND u.display_name ILIKE '%' || $2 || '%'
		ORDER BY lower(u.display_name) <> lower($3), char_length(u.display_name), u.display_name, u.id LIMIT $4`, userID, pattern, query, limit)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, scanPerson)
}

func (s *Store) Follows(ctx context.Context, userID uuid.UUID) (out Follows, err error) {
	list := func(query string) []Person {
		if err != nil {
			return nil
		}
		var rows pgx.Rows
		if rows, err = s.db.Query(ctx, query, userID); err != nil {
			return nil
		}
		var people []Person
		people, err = pgx.CollectRows(rows, scanPerson)
		return people
	}
	toMe := `SELECT ` + personColumns + ` FROM follows f JOIN users u ON u.id = f.follower_id` + joinMine + `WHERE f.followee_id = $1 AND `
	out.Requests = list(toMe + `f.approved_at IS NULL ORDER BY f.requested_at DESC, u.id`)
	out.Followers = list(toMe + `f.approved_at IS NOT NULL ORDER BY f.approved_at DESC, u.id`)
	out.Following = list(`SELECT ` + personColumns + ` FROM users u` + joinMine + `
		WHERE mine.approved_at IS NOT NULL ORDER BY mine.approved_at DESC, u.id`)
	return out, err
}

// RequestFollow はフォローを申請する。申請済みか、フォロー中なら何も変えない。今の状態を返す。
func (s *Store) RequestFollow(ctx context.Context, follower, followee uuid.UUID) (status string, err error) {
	if err := s.requireRow(ctx, `SELECT EXISTS (SELECT 1 FROM users WHERE id = $1)`, followee); err != nil {
		return "", err
	}
	// 変えない場合も行を返すよう、同じ値で更新する
	err = s.db.QueryRow(ctx, `
		INSERT INTO follows AS f (follower_id, followee_id) VALUES ($1, $2)
		ON CONFLICT (follower_id, followee_id) DO UPDATE SET requested_at = f.requested_at
		RETURNING CASE WHEN approved_at IS NULL THEN 'requested' ELSE 'following' END`, follower, followee).Scan(&status)
	return status, translate(err)
}

// ApproveFollow は届いた申請を承認する。承認済みでも成功とみなす。
func (s *Store) ApproveFollow(ctx context.Context, follower, followee uuid.UUID) error {
	tag, err := s.db.Exec(ctx, `
		UPDATE follows SET approved_at = coalesce(approved_at, now()) WHERE follower_id = $1 AND followee_id = $2`, follower, followee)
	if err == nil && tag.RowsAffected() == 0 {
		err = ErrNotFound // 相手が申請を取り消した
	}
	return err
}

// RemoveFollow は、フォローも申請もやめる。もともとなくても成功とみなす。
func (s *Store) RemoveFollow(ctx context.Context, follower, followee uuid.UUID) error {
	_, err := s.db.Exec(ctx, `DELETE FROM follows WHERE follower_id = $1 AND followee_id = $2`, follower, followee)
	return err
}
