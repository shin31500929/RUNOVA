// devapi は、Google や Apple の設定なしでログインできる開発用のサーバー。
// 本人確認をしないため、このコンピューターの中でしか動かない。本番には cmd/api を使う。
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"strings"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/shin31500929/RUNOVA/server/internal/api"
	"github.com/shin31500929/RUNOVA/server/internal/app"
	"github.com/shin31500929/RUNOVA/server/internal/auth"
)

func main() {
	app.Main(verifier)
}

func verifier(log *slog.Logger) (api.IDTokenVerifier, error) {
	host, _, err := net.SplitHostPort(app.Addr())
	if err != nil || !isLoopback(host) {
		return nil, errors.New("devapi: ADDR must be a loopback address")
	}
	db, err := pgxpool.ParseConfig(os.Getenv("DATABASE_URL"))
	remote := err != nil || !isLoopback(db.ConnConfig.Host)
	if !remote {
		for _, f := range db.ConnConfig.Fallbacks { // 接続先は複数書ける
			remote = remote || !isLoopback(f.Host)
		}
	}
	if remote {
		return nil, errors.New("devapi: DATABASE_URL must point to this computer")
	}
	log.Warn("development login is enabled: anyone on this computer can log in")
	return devIDs{}, nil
}

func isLoopback(host string) bool {
	ip := net.ParseIP(host)
	return host == "localhost" || ip != nil && ip.IsLoopback()
}

type devIDs struct{}

// Verify は "dev:名前" の形の ID トークンを、その名前の利用者として受け付ける。
func (devIDs) Verify(_ context.Context, _, rawToken, _ string) (string, error) {
	name, ok := strings.CutPrefix(rawToken, "dev:")
	if !ok || name == "" || len(name) > 64 {
		return "", fmt.Errorf("%w: not a development token", auth.ErrInvalidIDToken)
	}
	return rawToken, nil
}
