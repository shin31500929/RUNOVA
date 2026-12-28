package auth

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
)

// 本物の Google・Apple の代わりに、手元の鍵で署名したトークンを使う。
func TestVerifyIDToken(t *testing.T) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	other, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	b64 := base64.RawURLEncoding.EncodeToString
	jwks := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		json.NewEncoder(w).Encode(map[string]any{"keys": []any{map[string]string{
			"kty": "RSA", "alg": "RS256", "use": "sig", "kid": "k1",
			"n": b64(key.N.Bytes()), "e": b64(big.NewInt(int64(key.E)).Bytes()),
		}}})
	}))
	defer jwks.Close()
	v := NewIDTokenVerifier(context.Background(), map[string]Provider{
		"apple":  {Issuer: "https://issuer.test", JWKSURL: jwks.URL, ClientID: "app"},
		"google": Google(""),
	})

	const nonce = "0123456789abcdef"
	sum := sha256.Sum256([]byte(nonce))
	sign := func(signer *rsa.PrivateKey, change func(jwt.MapClaims)) string {
		c := jwt.MapClaims{"iss": "https://issuer.test", "aud": "app", "sub": "user-1",
			"exp": time.Now().Add(time.Minute).Unix(), "nonce": hex.EncodeToString(sum[:])}
		if change != nil {
			change(c)
		}
		token := jwt.NewWithClaims(jwt.SigningMethodRS256, c)
		token.Header["kid"] = "k1"
		s, err := token.SignedString(signer)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}

	if sub, err := v.Verify(context.Background(), "apple", sign(key, nil), nonce); err != nil || sub != "user-1" {
		t.Fatalf("valid token: sub=%q err=%v", sub, err)
	}
	for name, tc := range map[string]struct{ provider, token, nonce string }{
		"別の鍵で署名":    {"apple", sign(other, nil), nonce},
		"別の発行元":     {"apple", sign(key, func(c jwt.MapClaims) { c["iss"] = "https://evil.test" }), nonce},
		"別のアプリ宛て":   {"apple", sign(key, func(c jwt.MapClaims) { c["aud"] = "other" }), nonce},
		"期限切れ":      {"apple", sign(key, func(c jwt.MapClaims) { c["exp"] = time.Now().Add(-time.Minute).Unix() }), nonce},
		"nonceが違う":  {"apple", sign(key, nil), "ffffffffffffffff"},
		"nonceがない":  {"apple", sign(key, func(c jwt.MapClaims) { delete(c, "nonce") }), nonce},
		"利用者IDがない":  {"apple", sign(key, func(c jwt.MapClaims) { delete(c, "sub") }), nonce},
		"未設定のログイン元": {"google", sign(key, nil), nonce},
		"形式が不正":     {"apple", "not-a-token", nonce},
	} {
		t.Run(name, func(t *testing.T) {
			if _, err := v.Verify(context.Background(), tc.provider, tc.token, tc.nonce); !errors.Is(err, ErrInvalidIDToken) {
				t.Fatalf("err = %v", err)
			}
		})
	}
}

func TestAccessTokens(t *testing.T) {
	a, err := NewAccessTokens(strings.Repeat("a", 32))
	if err != nil {
		t.Fatal(err)
	}
	b, _ := NewAccessTokens(strings.Repeat("b", 32))
	id := Identity{uuid.New(), uuid.New()}
	token, _, err := a.Issue(id, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if got, err := a.Parse(token); err != nil || got != id {
		t.Fatalf("got %v, %v", got, err)
	}
	if _, err := b.Parse(token); err == nil {
		t.Error("別の秘密鍵のトークンを受け付けた")
	}
	old, _, _ := a.Issue(id, time.Now().Add(-AccessTokenTTL-time.Second))
	if _, err := a.Parse(old); err == nil {
		t.Error("期限切れのトークンを受け付けた")
	}
	unsigned, _ := jwt.NewWithClaims(jwt.SigningMethodNone, jwt.MapClaims{"sub": id.UserID.String()}).SignedString(jwt.UnsafeAllowNoneSignatureType)
	if _, err := a.Parse(unsigned); err == nil {
		t.Error("署名なしのトークンを受け付けた")
	}
	if _, err := NewAccessTokens("short"); err == nil {
		t.Error("短い秘密鍵を受け付けた")
	}
}
