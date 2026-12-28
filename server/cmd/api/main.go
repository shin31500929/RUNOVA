package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/shin31500929/RUNOVA/server/internal/api"
	"github.com/shin31500929/RUNOVA/server/internal/auth"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := serve(log); err != nil {
		log.Error("server stopped", slog.Any("error", err))
		os.Exit(1)
	}
}

func serve(log *slog.Logger) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	access, err := auth.NewAccessTokens(os.Getenv("JWT_SECRET"))
	if err != nil {
		return err
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		return errors.New("DATABASE_URL is required")
	}
	db, err := pgxpool.New(ctx, dsn)
	if err != nil {
		return errors.New("DATABASE_URL is invalid") // 元のエラーは接続情報を含みうるので出さない
	}
	defer db.Close()
	if err := db.Ping(ctx); err != nil {
		return fmt.Errorf("connect to database: %w", err)
	}

	providers := map[string]auth.Provider{
		"google": auth.Google(os.Getenv("GOOGLE_CLIENT_ID")),
		"apple":  auth.Apple(os.Getenv("APPLE_CLIENT_ID")),
	}
	for name, p := range providers {
		if p.ClientID == "" {
			log.Warn("login provider is disabled: client id is not set", slog.String("provider", name))
		}
	}

	addr := os.Getenv("ADDR")
	if addr == "" {
		addr = "127.0.0.1:8080"
	}
	srv := &http.Server{
		Addr:              addr,
		Handler:           api.New(store.New(db), auth.NewIDTokenVerifier(context.Background(), providers), access, log),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       60 * time.Second, // 弱い電波での送信を考慮
		WriteTimeout:      90 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	log.Info("listening", slog.String("addr", addr))
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	return srv.Shutdown(shutdown)
}
