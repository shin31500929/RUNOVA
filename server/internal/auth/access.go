package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
)

const (
	AccessTokenTTL = 15 * time.Minute
	issuer         = "runova"
	audience       = "runova-api"
)

var ErrInvalidAccessToken = errors.New("invalid access token")

// Identity はアクセストークンが示す利用者とログイン。
type Identity struct {
	UserID    uuid.UUID
	SessionID uuid.UUID
}

type claims struct {
	SessionID string `json:"sid"`
	jwt.RegisteredClaims
}

type AccessTokens struct{ secret []byte }

func NewAccessTokens(secret string) (*AccessTokens, error) {
	if len(secret) < 32 {
		return nil, errors.New("JWT_SECRET must be at least 32 bytes")
	}
	return &AccessTokens{secret: []byte(secret)}, nil
}

func (a *AccessTokens) Issue(id Identity, now time.Time) (string, time.Time, error) {
	expires := now.Add(AccessTokenTTL).UTC().Truncate(time.Second)
	token, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims{
		SessionID: id.SessionID.String(),
		RegisteredClaims: jwt.RegisteredClaims{
			Issuer:    issuer,
			Audience:  jwt.ClaimStrings{audience},
			Subject:   id.UserID.String(),
			IssuedAt:  jwt.NewNumericDate(now),
			ExpiresAt: jwt.NewNumericDate(expires),
		},
	}).SignedString(a.secret)
	return token, expires, err
}

func (a *AccessTokens) Parse(raw string) (Identity, error) {
	var c claims
	_, err := jwt.ParseWithClaims(raw, &c, func(*jwt.Token) (any, error) { return a.secret, nil },
		jwt.WithValidMethods([]string{jwt.SigningMethodHS256.Alg()}),
		jwt.WithIssuer(issuer), jwt.WithAudience(audience), jwt.WithExpirationRequired())
	if err != nil {
		return Identity{}, ErrInvalidAccessToken
	}
	userID, err1 := uuid.Parse(c.Subject)
	sessionID, err2 := uuid.Parse(c.SessionID)
	if err1 != nil || err2 != nil {
		return Identity{}, ErrInvalidAccessToken
	}
	return Identity{UserID: userID, SessionID: sessionID}, nil
}

// NewRefreshToken は端末に渡す値と、DB に保存するハッシュを返す。
func NewRefreshToken() (token string, hash []byte) {
	b := make([]byte, 32)
	rand.Read(b) // Go 1.24 以降、失敗時はプロセスが止まるためエラーは返らない
	token = base64.RawURLEncoding.EncodeToString(b)
	return token, HashRefreshToken(token)
}

func HashRefreshToken(token string) []byte {
	sum := sha256.Sum256([]byte(token))
	return sum[:]
}
