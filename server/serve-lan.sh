#!/bin/bash
# 同じ Wi-Fi の iPhone からつなげるように、この Mac で API サーバーを動かす。信頼できる Wi-Fi でだけ使う
set -euo pipefail
cd "$(dirname "$0")/.."

port=8080
wifi=$(networksetup -listallhardwareports | awk '/Hardware Port: Wi-Fi/ { getline; print $2 }')
ip=$(ipconfig getifaddr "$wifi") || { echo "Wi-Fi につながっていません" >&2; exit 1; }
client=$(sed -n 's/^GOOGLE_CLIENT_ID *= *//p' ios/Config/Local.xcconfig 2>/dev/null || true)
[ -n "$client" ] || { echo "ios/Config/Local.xcconfig に GOOGLE_CLIENT_ID がありません" >&2; exit 1; }

docker compose up -d --wait
if ! docker compose exec -T db psql -U postgres -lqt | cut -d'|' -f1 | grep -qw runova; then
  docker compose exec -T db createdb -U postgres runova
  docker compose exec -T db psql -U postgres -d runova -v ON_ERROR_STOP=1 -q < db/schema.sql
fi
# 前の版で作った DB にも、記録を残したまま新しい表を足す
docker compose exec -T db psql -U postgres -d runova -v ON_ERROR_STOP=1 -q < db/upgrade.sql

# go run は毎回ちがう場所に作られ、ファイアウォールの許可を聞かれ続けるため、決まった場所に作る
bin="$HOME/Library/Caches/runova/runova-api"
(cd server && go build -o "$bin" ./cmd/api)

echo "API_HOST = $(scutil --get LocalHostName).local:$port"
# ほかのネットワークに移ったら届かなくなるよう、いまの Wi-Fi のアドレスでだけ待ち受ける
ADDR="$ip:$port" GOOGLE_CLIENT_ID="$client" JWT_SECRET="$(openssl rand -hex 32)" \
  DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/runova' exec "$bin"
