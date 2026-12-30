package store

import (
	"context"
	"errors"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

const (
	RefreshTokenTTL = 90 * 24 * time.Hour
	// 交換の応答が届かなかった端末のために、直前のトークンも受け付ける時間
	refreshGrace = 60 * time.Second
)

type Session struct {
	ID        uuid.UUID
	UserID    uuid.UUID
	ExpiresAt time.Time
}

type Consent struct {
	PolicyVersion string    `json:"policy_version"`
	GrantedAt     time.Time `json:"granted_at"`
}

type Me struct {
	ID                 uuid.UUID `json:"id"`
	DisplayName        string    `json:"display_name"`
	AvatarURL          *string   `json:"avatar_url"` // 画像を変えるたびに変わる。画像がなければ null
	DefaultTargetPaceS *int32    `json:"default_target_pace_s"`
	Identities         []string  `json:"identities"`
	HeartRateConsent   *Consent  `json:"heart_rate_consent"`
}

// Login はログイン情報に対応するユーザーを探し、なければ作って、セッションを始める。
func (s *Store) Login(ctx context.Context, provider, subject, displayName string, refreshHash []byte) (session Session, created bool, err error) {
	userID, err := s.findUser(ctx, provider, subject)
	if errors.Is(err, ErrNotFound) {
		userID, created, err = s.createUser(ctx, provider, subject, displayName)
	}
	if err != nil {
		return Session{}, false, err
	}
	session.UserID = userID
	err = s.db.QueryRow(ctx, `
		INSERT INTO auth_sessions (user_id, refresh_hash, expires_at)
		VALUES ($1, $2, now() + $3::interval) RETURNING id, expires_at`,
		userID, refreshHash, RefreshTokenTTL).Scan(&session.ID, &session.ExpiresAt)
	return session, created, translate(err)
}

func (s *Store) findUser(ctx context.Context, provider, subject string) (id uuid.UUID, err error) {
	err = s.db.QueryRow(ctx, `SELECT user_id FROM auth_identities WHERE provider = $1 AND subject = $2`,
		provider, subject).Scan(&id)
	if errors.Is(err, pgx.ErrNoRows) {
		err = ErrNotFound
	}
	return id, err
}

var errIdentityTaken = errors.New("identity was created concurrently")

func (s *Store) createUser(ctx context.Context, provider, subject, displayName string) (id uuid.UUID, created bool, err error) {
	err = pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		if err := tx.QueryRow(ctx, `INSERT INTO users (display_name) VALUES ($1) RETURNING id`, displayName).Scan(&id); err != nil {
			return err
		}
		tag, err := tx.Exec(ctx, `
			INSERT INTO auth_identities (provider, subject, user_id) VALUES ($1, $2, $3)
			ON CONFLICT (provider, subject) DO NOTHING`, provider, subject, id)
		if err == nil && tag.RowsAffected() == 0 {
			return errIdentityTaken // 作りかけのユーザーを取り消す
		}
		return err
	})
	if errors.Is(err, errIdentityTaken) {
		id, err = s.findUser(ctx, provider, subject)
		return id, false, err
	}
	return id, err == nil, translate(err)
}

// Refresh はリフレッシュトークンを新しいものに置き換える。
// 猶予を過ぎた古いトークンが使われたら、盗用の疑いがあるとみなしてセッションを消す。
func (s *Store) Refresh(ctx context.Context, oldHash, newHash []byte) (session Session, err error) {
	revoked := false
	err = pgx.BeginFunc(ctx, s.db, func(tx pgx.Tx) error {
		var isCurrent, inGrace, expired bool
		err := tx.QueryRow(ctx, `
			SELECT id, user_id, refresh_hash = $1, rotated_at > clock_timestamp() - $2::interval, expires_at <= now()
			FROM auth_sessions WHERE refresh_hash = $1 OR previous_refresh_hash = $1
			FOR UPDATE`, oldHash, refreshGrace).Scan(&session.ID, &session.UserID, &isCurrent, &inGrace, &expired)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrSessionRevoked
		}
		if err != nil {
			return err
		}
		if expired || !isCurrent && !inGrace {
			revoked = true // 削除を確定させるため、ここではエラーを返さない
			_, err := tx.Exec(ctx, `DELETE FROM auth_sessions WHERE id = $1`, session.ID)
			return err
		}
		// 直前のトークンでの再試行では rotated_at を動かさず、猶予が延び続けないようにする
		return tx.QueryRow(ctx, `
			UPDATE auth_sessions SET
				refresh_hash = $2,
				previous_refresh_hash = CASE WHEN $3 THEN refresh_hash ELSE previous_refresh_hash END,
				rotated_at = CASE WHEN $3 THEN clock_timestamp() ELSE rotated_at END,
				expires_at = now() + $4::interval
			WHERE id = $1 RETURNING expires_at`,
			session.ID, newHash, isCurrent, RefreshTokenTTL).Scan(&session.ExpiresAt)
	})
	if err == nil && revoked {
		err = ErrSessionRevoked
	}
	return session, err
}

// CheckSession は、ログアウトやアカウント削除をアクセストークンの期限前でも反映させる。
func (s *Store) CheckSession(ctx context.Context, sessionID, userID uuid.UUID) error {
	var ok bool
	err := s.db.QueryRow(ctx, `
		SELECT EXISTS (SELECT 1 FROM auth_sessions WHERE id = $1 AND user_id = $2 AND expires_at > now())`,
		sessionID, userID).Scan(&ok)
	if err == nil && !ok {
		err = ErrSessionRevoked
	}
	return err
}

func (s *Store) Logout(ctx context.Context, sessionID uuid.UUID) error {
	_, err := s.db.Exec(ctx, `DELETE FROM auth_sessions WHERE id = $1`, sessionID)
	return err
}

func (s *Store) Me(ctx context.Context, userID uuid.UUID) (me Me, err error) {
	var version, avatarKey *string
	var granted *time.Time
	err = s.db.QueryRow(ctx, `
		SELECT u.id, u.display_name, u.avatar_key, u.default_target_pace_s,
			ARRAY(SELECT provider FROM auth_identities WHERE user_id = u.id ORDER BY provider),
			c.policy_version, c.granted_at
		FROM users u
		LEFT JOIN heart_rate_consents c ON c.user_id = u.id AND c.revoked_at IS NULL
		WHERE u.id = $1`, userID).
		Scan(&me.ID, &me.DisplayName, &avatarKey, &me.DefaultTargetPaceS, &me.Identities, &version, &granted)
	if errors.Is(err, pgx.ErrNoRows) {
		return me, ErrSessionRevoked
	}
	if avatarKey != nil {
		me.AvatarURL = new("/v1/me/avatar?v=" + *avatarKey)
	}
	if version != nil && granted != nil {
		me.HeartRateConsent = &Consent{*version, granted.UTC()}
	}
	return me, err
}

// UpdateMe は指定された項目だけを変える。pace は setPace が true のときだけ使い、nil なら未設定に戻す。
func (s *Store) UpdateMe(ctx context.Context, userID uuid.UUID, displayName *string, setPace bool, pace *int32) error {
	tag, err := s.db.Exec(ctx, `
		UPDATE users SET
			display_name = coalesce($2, display_name),
			default_target_pace_s = CASE WHEN $3 THEN $4::int ELSE default_target_pace_s END
		WHERE id = $1`, userID, displayName, setPace, pace)
	if err == nil && tag.RowsAffected() == 0 {
		return ErrSessionRevoked
	}
	return translate(err)
}
