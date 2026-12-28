package store

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

// GrantHeartRateConsent は同意を登録する。同じ版への同意が有効なら何も変えない。
// 別の版に同意し直したときは、前の同意を履歴に残し、保存済みの心拍数は消さない。
func (s *Store) GrantHeartRateConsent(ctx context.Context, userID uuid.UUID, policyVersion string) (c Consent, err error) {
	err = pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		// 同じユーザーの登録を1つずつ処理する。走行の保存は待たせない
		var exists bool
		err := tx.QueryRow(ctx, `SELECT true FROM users WHERE id = $1 FOR NO KEY UPDATE`, userID).Scan(&exists)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrSessionRevoked
		}
		if err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `
			UPDATE heart_rate_consents SET revoked_at = clock_timestamp(), superseded = true
			WHERE user_id = $1 AND revoked_at IS NULL AND policy_version <> $2`, userID, policyVersion); err != nil {
			return err
		}
		if _, err := tx.Exec(ctx, `
			INSERT INTO heart_rate_consents (user_id, policy_version, granted_at) VALUES ($1, $2, clock_timestamp())
			ON CONFLICT (user_id) WHERE revoked_at IS NULL DO NOTHING`, userID, policyVersion); err != nil {
			return err
		}
		return tx.QueryRow(ctx, `
			SELECT policy_version, granted_at FROM heart_rate_consents
			WHERE user_id = $1 AND revoked_at IS NULL`, userID).Scan(&c.PolicyVersion, &c.GrantedAt)
	})
	c.GrantedAt = c.GrantedAt.UTC()
	return c, translate(err)
}

// RevokeHeartRateConsent は同意を撤回する。保存済みの心拍数は DB のトリガーが同時に消す。
func (s *Store) RevokeHeartRateConsent(ctx context.Context, userID uuid.UUID) error {
	_, err := s.db.Exec(ctx, `
		UPDATE heart_rate_consents SET revoked_at = clock_timestamp()
		WHERE user_id = $1 AND revoked_at IS NULL`, userID)
	return err
}

// lockHeartRateConsent は有効な同意の行をロックし、保存が終わるまで撤回を待たせる。
func lockHeartRateConsent(ctx context.Context, tx pgx.Tx, userID uuid.UUID) (consented bool, err error) {
	// 待っている間に別の版へ更新されると、1回目では新しい行が見えないため、もう一度だけ探す
	for range 2 {
		err = tx.QueryRow(ctx, `
			SELECT true FROM heart_rate_consents
			WHERE user_id = $1 AND revoked_at IS NULL FOR SHARE`, userID).Scan(&consented)
		if !errors.Is(err, pgx.ErrNoRows) {
			return consented, err
		}
	}
	return false, nil
}
