package store

import (
	"context"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// DeleteAccount はユーザーと全データを消す。走行、同意、セッションなどは外部キーの連鎖で消える。
// すでに消えていても成功とみなす。
func (s *Store) DeleteAccount(ctx context.Context, userID uuid.UUID) error {
	return pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		// 走行の保存や削除は、同意や走行の行をロックした後で users の行を参照する。
		// 互いに待ち合わないよう、その参照は妨げないロックから始め、同じ行を先に押さえる
		for _, q := range []string{
			`SELECT 1 FROM users WHERE id = $1 FOR NO KEY UPDATE`,
			`SELECT 1 FROM heart_rate_consents WHERE user_id = $1 ORDER BY id FOR UPDATE`,
			`SELECT 1 FROM runs WHERE user_id = $1 ORDER BY id FOR UPDATE`,
			`DELETE FROM users WHERE id = $1`,
		} {
			if _, err := tx.Exec(ctx, q, userID); err != nil {
				return err
			}
		}
		return nil
	})
}

func (s *Store) UserExists(ctx context.Context, userID uuid.UUID) (ok bool, err error) {
	err = s.db.QueryRow(ctx, `SELECT EXISTS (SELECT 1 FROM users WHERE id = $1)`, userID).Scan(&ok)
	return ok, err
}
