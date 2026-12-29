# RUNOVA iPhone / Apple Watch（試作）

Watch 単体と iPhone で走行を記録し、Watch の記録を iPhone に集めて結果を見るための試作です。GPS の精度、電池、記録の失われにくさを実機で確かめることが目的です。

| 場所 | 内容 |
|---|---|
| `RunCore` | 記録の保存と復元、距離、区間、スコア、集計。画面に依存せず、Mac でテストできる |
| `RunCore` の `RunAPI` | サーバーへのログインと記録の送信。iPhone だけが使う |
| `Shared` | 両方のアプリで使う計測処理、目標の入力、アプリアイコン |
| `RUNOVAWatch` | Watch アプリ。ワークアウト、心拍数、iPhone への転送 |
| `RUNOVA` | iPhone アプリ。スプラッシュ画面、計測、履歴、結果、週・月・年の集計（端末内の記録から計算）、プロフィールの編集、心拍数の保存への同意、記録と GPS ログの削除、アカウントの削除 |

まだないもの: Apple でのログイン、公開サーバー（実機からの送信）、両端末での同時計測と統合、iPhone での HealthKit への書き込み、ルートの HealthKit への保存。

## テスト

```bash
cd ios/RunCore && swift test
```

開発用のサーバーを使うテストは、`RUNOVA_API_URL` がないと省略されます。[サーバーの README](../server/README.md) のとおり DB を用意し、`server` フォルダで起動してから実行します。

```bash
DATABASE_URL='postgres://postgres:runova-local@127.0.0.1:55432/runova' JWT_SECRET="$(openssl rand -hex 32)" go run ./cmd/devapi
```

```bash
RUNOVA_API_URL=http://127.0.0.1:8080/v1 swift test
```

同じサーバーを動かしておくと、シミュレーターの iPhone アプリからも記録を送れます。履歴の右上から「開発用ログイン」を選んでください。A と B は、アカウントの切り替えを試すための別の利用者です。実機のアプリはまだサーバーに送りません。

シミュレーターでは、計測、復元、ヘルスケアへの保存を確認できます。Watch から iPhone への記録の転送（`transferFile`）と、iPhone から Watch への目標ペースの反映（`updateApplicationContext`）は届かないため、実機で確認してください。

## Google ログインを試す

1. Google Cloud で、種類が「iOS」、バンドル ID が `com.shin31500929.runova` の OAuth クライアント ID を作る。
2. `ios/Config/Local.xcconfig` に `GOOGLE_CLIENT_ID = <クライアントID>` と書く（Git には入りません）。
3. サーバーを `./cmd/devapi` ではなく `./cmd/api` で、同じ値を環境変数 `GOOGLE_CLIENT_ID` に入れて起動する。
4. シミュレーターの履歴の右上から「Googleでログイン」を選ぶ。

Google からは、利用者を区別する ID だけを受け取ります。名前とメールアドレスは求めません。

## 記録の持ち主

記録は、ログイン中のアカウントのものになり、ほかのアカウントには送りません。ログアウト中に走った記録は、次にログインしたアカウントのものになります。別のアカウントでログインすると、前のアカウントの記録は履歴から隠れますが、端末には残ります。

## 一覧の控え

記録が増えても起動が遅くならないよう、距離、時間、スコアなど一覧と集計に使う値を `summaries.json` に控えます。記録ファイルの大きさか更新日時が変わると、その記録だけを計算し直します。消えても記録ファイルから作り直せます。距離やスコアの計算方法を変えたら、`SummaryCache.currentVersion` を上げてください。

## 実機で動かす

1. `ios/Config/Local.xcconfig` を作り、`DEVELOPMENT_TEAM = <チームID>` と書く（Git には入りません）。
2. `ios/RUNOVA.xcodeproj` を Xcode で開き、スキーム `RUNOVA` を iPhone で、`RUNOVAWatch` を Watch で実行する。
3. iPhone と Watch で、位置情報（正確な位置情報もオン）、モーション、ヘルスケアを許可する。

Bundle ID を変える場合は、`ios/Config/Base.xcconfig` の `APP_BUNDLE_ID` だけを変えてください。

起動画面の絵や色を変えたときは、端末を再起動してから入れ直してください。そのまま上書きすると、iOS が前の起動画面を使い続けることがあります。

## 試走で確かめること

結果画面の「計測の診断」で確認し、右上の共有ボタンで記録ファイルを取り出せます。記録ファイルには位置と心拍数が含まれるため、公開の場所には置かないでください。

| 確かめること | 方法 | 基準 |
|---|---|---|
| Watch 単体の記録と転送 | iPhone を家に置いて Watch だけで 5 km 走り、帰宅後に iPhone の履歴を見る | 1 件だけ届く |
| 距離の精度 | 計測済みの 5 km コースを走る | 誤差 ±3% 以内。ヘルスケアの距離とも比べる |
| 電池 | 満充電から Watch で 2 時間記録する | 最後まで記録が続く |
| 強制終了 | Watch での走行中にアプリを終了し、開き直す | 失われる記録が 10 秒以内 |
| 許可なし | ヘルスケアの許可をすべて拒否して走る | 距離と時間を記録できる |
| 画面を消した状態 | 手首を下ろしたまま 10 分走る | 「最長の欠け」が 30 秒未満 |
