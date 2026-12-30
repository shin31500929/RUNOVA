# RUNOVA API サーバー

`api/openapi.yaml` のうち、次の操作を実装しています。

| 操作 | 内容 |
|---|---|
| POST /v1/auth/sessions | Google・Apple でログイン |
| POST /v1/auth/refresh | トークンの交換 |
| POST /v1/auth/logout | ログアウト |
| GET /v1/me | 自分の情報 |
| PATCH /v1/me | プロフィールの変更 |
| GET・PUT・DELETE /v1/me/avatar | プロフィール画像の取得・設定・削除（画像は DB に保存） |
| POST /v1/me/deletion | アカウントと全データの削除（Apple 側の連携解除は未実装） |
| PUT /v1/runs/{run_id} | 走行の保存・更新 |
| GET /v1/runs | 履歴の一覧 |
| GET /v1/runs/{run_id} | 走行の詳細 |
| GET /v1/runs/{run_id}/series | GPS・ケイデンス・心拍数の時系列 |
| DELETE /v1/runs/{run_id} | 走行の削除 |
| DELETE /v1/runs/{run_id}/gps | GPS ログだけの削除 |
| PUT /v1/me/consents/heart-rate | 心拍数の保存への同意 |
| DELETE /v1/me/consents/heart-rate | 同意の撤回と心拍数の削除 |
| GET /v1/stats | 週・月・年ごとの集計 |
| GET /v1/timeline | 自分とフォロー中の人の走行を新しい順に取得。投稿は別に保存せず、走行の記録から作る |
| GET /v1/users/{user_id}/avatar | 利用者の画像 |
| GET /v1/users?q= | 表示名で利用者を探す |
| PUT・DELETE /v1/users/{user_id}/follow | フォローの申請・取り消し |
| GET /v1/me/follows | 届いた申請、フォロワー、フォロー中の一覧 |
| PUT・DELETE /v1/me/followers/{user_id} | 申請の承認、申請の拒否やフォロワーの削除 |

ほかの操作と、ログインの回数制限（429）は未実装です。

## 起動

リポジトリのルートで、開発用の DB を用意します。

```bash
docker compose up -d --wait
docker compose exec db createdb -U postgres runova
docker compose exec -T db psql -U postgres -d runova -v ON_ERROR_STOP=1 -q < db/schema.sql
```

`db/schema.sql` が変わったら、次のコマンドで、データを残したまま今の形にそろえます（`serve-lan.sh` は起動のたびに自動で行います）。表を変えるときは、`db/upgrade.sql` にも同じ変更を書いてください。

```bash
docker compose exec -T db psql -U postgres -d runova -v ON_ERROR_STOP=1 -q < db/upgrade.sql
```

`server` フォルダで起動します。

```bash
DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/runova' JWT_SECRET="$(openssl rand -hex 32)" go run ./cmd/api
```

Google や Apple の設定がまだないときは、`./cmd/api` の代わりに `./cmd/devapi` を起動します。`dev:名前` という ID トークンで誰でもログインできる開発用のサーバーで、このコンピューターの中でしか動きません。

| 環境変数 | 必須 | 内容 |
|---|---|---|
| DATABASE_URL | はい | PostgreSQL の接続先 |
| JWT_SECRET | はい | 32 バイト以上の乱数。変えると発行済みのアクセストークンが無効になる |
| GOOGLE_CLIENT_ID | いいえ | iOS アプリのクライアント ID。ないと Google ログインは使えない |
| APPLE_CLIENT_ID | いいえ | iOS アプリの Bundle ID。ないと Apple ログインは使えない |
| ADDR | いいえ | 待ち受け先。既定は 127.0.0.1:8080 |

DB に接続できていれば、`GET /healthz` が 204 を返します。

## テスト

テストごとに一時的なデータベースを作り、終わると消します。

```bash
TEST_DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/postgres' go test -race ./...
```

`TEST_DATABASE_URL` がないと、DB を使うテストは省略されます。
