package main

import (
	"context"
	"log/slog"
	"os"

	"github.com/shin31500929/RUNOVA/server/internal/api"
	"github.com/shin31500929/RUNOVA/server/internal/app"
	"github.com/shin31500929/RUNOVA/server/internal/auth"
)

func main() {
	app.Main(verifier)
}

func verifier(log *slog.Logger) (api.IDTokenVerifier, error) {
	providers := map[string]auth.Provider{
		"google": auth.Google(os.Getenv("GOOGLE_CLIENT_ID")),
		"apple":  auth.Apple(os.Getenv("APPLE_CLIENT_ID")),
	}
	for name, p := range providers {
		if p.ClientID == "" {
			log.Warn("login provider is disabled: client id is not set", slog.String("provider", name))
		}
	}
	return auth.NewIDTokenVerifier(context.Background(), providers), nil
}
