# RUNOVA

iPhone と Apple Watch で走行を記録し、ペースの安定や目標の達成をスコアで振り返るランニングアプリです。iOS アプリ、watchOS アプリと、記録を保存する API サーバーが入っています。

> [!NOTE]
> 試作の段階です。App Store では配布しておらず、公開サーバーもありません。使うには、自分の Mac でアプリをビルドし、サーバーを動かします。

| タイムライン | 計測中 | 走行の詳細 | 集計 |
|---|---|---|---|
| <img src="docs/images/timeline.png" width="200" alt="フォロー中の人の走行が並ぶタイムライン"> | <img src="docs/images/recording.png" width="200" alt="距離、時間、ペースを表示する計測中の画面"> | <img src="docs/images/detail.png" width="200" alt="走ったルートの地図と結果"> | <img src="docs/images/stats.png" width="200" alt="週ごとの距離のグラフと集計"> |

画面の記録は、撮影用に作ったものです。

## できること

- **ルート作成**: スタートと、距離か時間を選ぶと、戻ってくるルートか片道のルートを 3 案作ります。カードを見比べて選びます。「公園を通る」のような希望は、iPhone の中の AI が読みます。地図をタップして手でも作れます。計測中は、ルートと今いる場所を地図で見られます。
- **計測**: iPhone でも、Watch だけでも測れます。距離か時間の目標と目標ペースを決めて走り、途中でアプリが落ちても、残った記録から再開できます。
- **振り返り**: ルートの地図、区間ごとのペース、心拍数（Watch で測ったとき）、ケイデンス、週・月・年の集計を見られます。
- **スコア**: 1 km 以上の走行に、100 点満点で点が付きます。内訳は、ペース維持 70 点、安定性 20 点、目標達成度 10 点です。
- **タイムライン**: サーバーに保存した走行が自動で載り、承認したフォロワーだけが見られます。
- **ヘルスケア**: ワークアウトとルートを保存します。
- **復元**: 機種変更や入れ直しの後にログインすると、サーバーにある記録が戻ります。

## 構成

```mermaid
flowchart LR
    Watch[Watch アプリ] -- 記録 --> iPhone[iPhone アプリ]
    iPhone -- 目標ペース --> Watch
    iPhone <-- 同じ Wi-Fi --> API[API サーバー]
    API <--> DB[(PostgreSQL + PostGIS)]
```

| 場所 | 内容 | 主な技術 |
|---|---|---|
| [`ios/`](ios/README.md) | iPhone と Watch のアプリ、共通の処理 `RunCore` | Swift 6、SwiftUI、HealthKit |
| [`server/`](server/README.md) | API サーバー | Go、Gin、pgx |
| [`api/openapi.yaml`](api/openapi.yaml) | API の仕様（未実装の操作も含む） | OpenAPI 3.1 |
| [`db/`](db) | DB の定義と、既存の DB を今の形にそろえる SQL | PostgreSQL、PostGIS |
| [`compose.yaml`](compose.yaml) | 開発とテスト用の DB | Docker Compose |

## 必要なもの

- Mac と、iOS 18・watchOS 11 以降に対応した Xcode
- Docker
- Go（バージョンは [`server/go.mod`](server/go.mod) を参照）
- 実機で動かす場合は、iOS 18 以降の iPhone（Watch も使うなら watchOS 11 以降の Apple Watch）と、Google の OAuth クライアント ID

## シミュレーターで試す

Google の設定なしで、開発用のログインを使って試せます。

1. リポジトリのルートで DB を用意します。`createdb` と `schema.sql` の行は、初回だけ実行します。

   ```bash
   docker compose up -d --wait
   docker compose exec db createdb -U postgres runova
   docker compose exec -T db psql -U postgres -d runova -v ON_ERROR_STOP=1 -q < db/schema.sql
   ```

2. 開発用のサーバーを起動します。

   ```bash
   cd server
   DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/runova' JWT_SECRET="$(openssl rand -hex 32)" go run ./cmd/devapi
   ```

3. `ios/RUNOVA.xcodeproj` を Xcode で開き、スキーム `RUNOVA` を iPhone のシミュレーターで実行します。ログイン画面では「開発用」を選びます。

## 実機で動かす

`ios/Config/Local.xcconfig` を作り、次の値を書きます。このファイルは Git に入りません。

```
DEVELOPMENT_TEAM = <チームID>
GOOGLE_CLIENT_ID = <iOS 用のクライアント ID>
API_HOST = <serve-lan.sh が表示する値>
```

サーバーは、Mac と iPhone を同じ Wi-Fi につなぎ、リポジトリのルートで起動します。DB の用意と更新も自動で行います。

```bash
./server/serve-lan.sh
```

クライアント ID の作り方や許可の設定は、[iOS の README](ios/README.md#実機からログインする) にあります。通信は暗号化されないため、自宅など信頼できる Wi-Fi でだけ使ってください。外で走った記録は端末に残り、戻ってからアプリを開くと送られます。

## テスト

```bash
# アプリの共通処理
(cd ios/RunCore && swift test)

# サーバー（先に docker compose up -d --wait で DB を起動）
(cd server && TEST_DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/postgres' go test -race ./...)
```

`main` への push では、GitHub Actions が両方のテストとアプリのビルドを行います。

## 位置情報と心拍数の扱い

- タイムラインでほかの人に見えるルートからは、出発地と到着地のまわり（200 m 以上）をサーバーが除きます。自分の走行は、自分にだけ全体が見えます。
- 心拍数は、同意したときだけサーバーに保存し、タイムラインには出しません。同意を取り消すと、サーバーの心拍数を消します。
- 記録、GPS ログ、アカウントは、アプリから削除できます。ヘルスケアに保存した分は残ります。
- 表示名と画像は、ログインした人なら誰でも検索できます。

## まだないもの

- 公開サーバー（外出先からのログインと送信）
- Apple でのログイン（アプリ側）
- iPhone と Watch の同時計測と、その統合
