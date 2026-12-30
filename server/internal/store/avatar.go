package store

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

type Avatar struct {
	ContentType string
	Data        []byte
}

func (s *Store) Avatar(ctx context.Context, userID uuid.UUID) (a Avatar, err error) {
	err = s.db.QueryRow(ctx, `SELECT content_type, data FROM user_avatars WHERE user_id = $1`, userID).Scan(&a.ContentType, &a.Data)
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrNotFound
	}
	return a, err
}

// SetAvatar は画像を置き換える。a が nil なら消す。すでになくても成功とみなす。
func (s *Store) SetAvatar(ctx context.Context, userID uuid.UUID, a *Avatar) error {
	var key *string
	if a != nil {
		key = new(uuid.NewString())
	}
	return translate(pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		// 先に users の行を押さえ、同時に変えても、キーと画像の組が食い違わないようにする
		tag, err := tx.Exec(ctx, `UPDATE users SET avatar_key = $2 WHERE id = $1`, userID, key)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 {
			return ErrSessionRevoked
		}
		if a == nil {
			_, err = tx.Exec(ctx, `DELETE FROM user_avatars WHERE user_id = $1`, userID)
			return err
		}
		_, err = tx.Exec(ctx, `
			INSERT INTO user_avatars (user_id, content_type, data) VALUES ($1, $2, $3)
			ON CONFLICT (user_id) DO UPDATE SET content_type = excluded.content_type, data = excluded.data`,
			userID, a.ContentType, a.Data)
		return err
	}))
}
