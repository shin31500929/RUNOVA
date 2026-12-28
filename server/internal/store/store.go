// Package store は PostgreSQL への読み書きを扱う。
package store

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

var (
	ErrNotFound         = errors.New("not found")
	ErrSessionRevoked   = errors.New("session revoked")
	ErrRunDeleted       = errors.New("run deleted")
	ErrRunIDUnavailable = errors.New("run id unavailable")
	ErrInvalidData      = errors.New("data rejected by database")
)

// StaleRevisionError は、保存済みの版のほうが新しいことを示す。
type StaleRevisionError struct{ Current int32 }

func (e *StaleRevisionError) Error() string { return "stale revision" }

type Store struct{ db *pgxpool.Pool }

func New(db *pgxpool.Pool) *Store { return &Store{db: db} }

func (s *Store) Ping(ctx context.Context) error { return s.db.Ping(ctx) }

// translate は db/schema.sql のエラーコードを Go のエラーに変える。
func translate(err error) error {
	var pg *pgconn.PgError
	if !errors.As(err, &pg) {
		return err
	}
	switch {
	case pg.Code == "RN001":
		return ErrRunDeleted
	case pg.Code == "23503": // 処理中にアカウントが消えた
		return ErrSessionRevoked
	case pg.Code == "23514", pg.Code[:2] == "22": // CHECK 制約違反、値の範囲外など
		return errors.Join(ErrInvalidData, err)
	}
	return err
}
