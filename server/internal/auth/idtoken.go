// Package auth は ID トークンの検証と、RUNOVA のトークン発行を扱う。
package auth

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/coreos/go-oidc/v3/oidc"
)

var ErrInvalidIDToken = errors.New("invalid id token")

// Provider はログイン元ごとの検証条件。
type Provider struct {
	Issuer   string
	JWKSURL  string
	ClientID string
}

func Google(clientID string) Provider {
	return Provider{"https://accounts.google.com", "https://www.googleapis.com/oauth2/v3/certs", clientID}
}

func Apple(clientID string) Provider {
	return Provider{"https://appleid.apple.com", "https://appleid.apple.com/auth/keys", clientID}
}

// IDTokenVerifier は設定済みのログイン元の ID トークンだけを受け付ける。
type IDTokenVerifier struct {
	verifiers map[string]*oidc.IDTokenVerifier
}

func NewIDTokenVerifier(ctx context.Context, providers map[string]Provider) *IDTokenVerifier {
	v := &IDTokenVerifier{verifiers: map[string]*oidc.IDTokenVerifier{}}
	for name, p := range providers {
		if p.ClientID == "" {
			continue
		}
		v.verifiers[name] = oidc.NewVerifier(p.Issuer, oidc.NewRemoteKeySet(ctx, p.JWKSURL), &oidc.Config{ClientID: p.ClientID})
	}
	return v
}

// Verify は署名・発行元・宛先・期限・nonce を確認し、利用者の不変の ID を返す。
// ID トークンの nonce は、端末が作った元の値の SHA-256（16 進小文字）であること。
func (v *IDTokenVerifier) Verify(ctx context.Context, provider, rawToken, nonce string) (string, error) {
	verifier, ok := v.verifiers[provider]
	if !ok {
		return "", fmt.Errorf("%w: provider %q is not configured", ErrInvalidIDToken, provider)
	}
	token, err := verifier.Verify(ctx, rawToken)
	if err != nil {
		return "", fmt.Errorf("%w: %w", ErrInvalidIDToken, err)
	}
	sum := sha256.Sum256([]byte(nonce))
	if subtle.ConstantTimeCompare([]byte(token.Nonce), []byte(hex.EncodeToString(sum[:]))) != 1 {
		return "", fmt.Errorf("%w: nonce mismatch", ErrInvalidIDToken)
	}
	if token.Subject == "" {
		return "", fmt.Errorf("%w: empty subject", ErrInvalidIDToken)
	}
	return token.Subject, nil
}
