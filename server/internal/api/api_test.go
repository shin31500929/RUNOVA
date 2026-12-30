package api

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/shin31500929/RUNOVA/server/internal/auth"
	"github.com/shin31500929/RUNOVA/server/internal/store"
)

type fakeIDs struct{}

func (fakeIDs) Verify(_ context.Context, provider, token, _ string) (string, error) {
	if !strings.HasPrefix(token, "ok:") {
		return "", auth.ErrInvalidIDToken
	}
	return provider + token, nil
}

type env struct {
	t   *testing.T
	db  *pgxpool.Pool
	url string
}

// newEnv はテストごとに空のデータベースを作り、db/schema.sql を適用する。
func newEnv(t *testing.T) *env {
	t.Helper()
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		if os.Getenv("CI") != "" {
			t.Fatal("CIではTEST_DATABASE_URLが必要です")
		}
		t.Skip("TEST_DATABASE_URLがないため省略")
	}
	ctx := context.Background()
	admin, err := pgx.Connect(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	name := "runova_test_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	if _, err := admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); err != nil {
			t.Error(err)
		}
		admin.Close(ctx)
	})
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.ConnConfig.Database = name
	cfg.MaxConns = 12
	db, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	schema, err := os.ReadFile("../../../db/schema.sql")
	if err != nil {
		t.Fatal(err)
	}
	conn, err := db.Acquire(ctx)
	if err != nil {
		t.Fatal(err)
	}
	_, err = conn.Conn().PgConn().Exec(ctx, string(schema)).ReadAll()
	conn.Release()
	if err != nil {
		t.Fatal(err)
	}
	access, err := auth.NewAccessTokens(strings.Repeat("s", 32))
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(New(store.New(db), fakeIDs{}, access, slog.New(slog.NewTextHandler(io.Discard, nil))))
	t.Cleanup(srv.Close)
	return &env{t, db, srv.URL}
}

func (e *env) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.db.Exec(context.Background(), sql, args...); err != nil {
		e.t.Fatal(err)
	}
}

func (e *env) count(sql string, args ...any) (n int) {
	e.t.Helper()
	if err := e.db.QueryRow(context.Background(), sql, args...).Scan(&n); err != nil {
		e.t.Fatal(err)
	}
	return n
}

type object = map[string]any

func (e *env) send(method, path, token string, body []byte, header ...string) (int, object) {
	req, err := http.NewRequest(method, e.url+path, bytes.NewReader(body))
	if err != nil {
		e.t.Error(err)
		return 0, nil
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	for i := 0; i+1 < len(header); i += 2 {
		req.Header.Set(header[i], header[i+1])
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Error(err)
		return 0, nil
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(res.Body)
	var out object
	if len(data) > 0 {
		if err := json.Unmarshal(data, &out); err != nil {
			e.t.Errorf("%s %s: JSONではない応答: %q", method, path, data)
		}
	}
	if res.StatusCode >= 400 && res.Header.Get("Content-Type") != "application/problem+json" {
		e.t.Errorf("%s %s: Content-Type = %q", method, path, res.Header.Get("Content-Type"))
	}
	return res.StatusCode, out
}

func (e *env) json(method, path, token string, body any) (int, object) {
	b, err := json.Marshal(body)
	if err != nil {
		e.t.Error(err)
	}
	return e.send(method, path, token, b)
}

// want は状態コードと、エラーなら code も確認する。
func (e *env) want(status int, code string, gotStatus int, got object) object {
	e.t.Helper()
	if gotStatus != status || code != "" && got["code"] != code {
		e.t.Fatalf("got %d %v, want %d %s", gotStatus, got, status, code)
	}
	return got
}

type login struct{ access, refresh, userID string }

func (e *env) login(who string) login {
	e.t.Helper()
	status, got := e.json("POST", "/v1/auth/sessions", "", object{"provider": "google", "id_token": "ok:" + who, "nonce": "0123456789abcdef"})
	if status != 200 && status != 201 {
		e.t.Fatalf("login: %d %v", status, got)
	}
	tk := got["tokens"].(object)
	return login{tk["access_token"].(string), tk["refresh_token"].(string), got["me"].(object)["id"].(string)}
}

func (e *env) consent(u login, version string) object {
	e.t.Helper()
	st, got := e.json("PUT", "/v1/me/consents/heart-rate", u.access, object{"policy_version": version})
	return e.want(200, "", st, got)
}

func sampleRun(revision int) object {
	return object{
		"revision": revision, "primary_device": "watch",
		"started_at": "2026-12-31T21:00:00Z", "ended_at": "2026-12-31T21:09:27Z", "time_zone": "Asia/Tokyo",
		"distance_m": 1500, "moving_ms": 567000,
		"goal":       object{"type": "distance", "distance_m": 1500, "target_pace_s": 360},
		"end_reason": "goal_reached",
		"score":      object{"formula_version": 1, "pace_points": 57.65, "stability_points": 18.52, "goal_points": 10, "total": 86},
		"splits": []object{
			{"split_no": 1, "distance_m": 500, "moving_ms": 180000, "is_valid": true},
			{"split_no": 2, "distance_m": 500, "moving_ms": 189000, "is_valid": true},
			{"split_no": 3, "distance_m": 500, "moving_ms": 198000, "is_valid": true},
		},
		"gps": []object{{"segment_no": 1, "source_device": "watch", "is_filled": false,
			"elapsed_ms": []int{0, 1000, 2500}, "lat": []float64{35.68, 35.68, 35.68}, "lon": []float64{139.7, 139.70003, 139.70006},
			"altitude_m": []float64{10, 10.2, 10.1}, "accuracy_m": []float64{5, 5, 6}}},
		"cadence":    object{"elapsed_ms": []int{0, 5000}, "spm": []float64{168, 171.5}},
		"heart_rate": object{"elapsed_ms": []int{0, 5000}, "bpm": []int{120, 127}},
	}
}

func TestLoginSaveHistory(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	e.consent(u, "1")
	id := uuid.NewString()

	st, got := e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(1))
	e.want(201, "", st, got)
	if len(got["skipped"].([]any)) != 0 || got["run_id"] != id {
		t.Fatalf("result = %v", got)
	}
	st, got = e.json("GET", "/v1/runs", u.access, nil)
	items := e.want(200, "", st, got)["items"].([]any)
	if len(items) != 1 || got["next_cursor"] != nil {
		t.Fatalf("list = %v", got)
	}
	item := items[0].(object)
	if item["local_date"] != "2027-01-01" || item["avg_pace_s"] != 378.0 || item["started_at"] != "2026-12-31T21:00:00Z" {
		t.Errorf("summary = %v", item)
	}
	if s := item["score"].(object); s["total"] != 86.0 || s["pace_points"] != 57.65 || s["stability_points"] != 18.52 {
		t.Errorf("score = %v", s)
	}
	st, got = e.json("GET", "/v1/runs/"+id, u.access, nil)
	e.want(200, "", st, got)
	if len(got["splits"].([]any)) != 3 || got["avg_bpm"] != 124.0 || got["max_bpm"] != 127.0 || got["gps_deleted_at"] != nil {
		t.Errorf("detail = %v", got)
	}
	// 経緯度の順番と、経過時間が正しく入っていること
	if e.count(`SELECT count(*) FROM gps_segments WHERE ST_X(ST_StartPoint(path)) = 139.7 AND ST_Y(ST_StartPoint(path)) = 35.68
		AND ST_Z(ST_StartPoint(path)) = 10 AND ST_M(ST_EndPoint(path)) = 2.5 AND accuracy_m = '{5,5,6}'`) != 1 {
		t.Error("GPSログの内容が違う")
	}
}

func TestResendAndRevision(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	path := "/v1/runs/" + uuid.NewString()
	st, got := e.json("PUT", path, u.access, sampleRun(1))
	e.want(201, "", st, got)
	for range 3 {
		st, got = e.json("PUT", path, u.access, sampleRun(1))
		e.want(200, "", st, got)
	}
	if fmt.Sprint(got["skipped"]) != "[map[field:heart_rate reason:consent_required]]" {
		t.Errorf("再送でもskippedを返す: %v", got["skipped"])
	}
	next := sampleRun(3)
	next["splits"] = []object{}
	next["score"], next["gps"], next["cadence"], next["heart_rate"] = nil, nil, nil, nil
	next["goal"] = object{"type": "duration", "duration_s": 600, "target_pace_s": 300}
	st, got = e.json("PUT", path, u.access, next)
	e.want(200, "", st, got)
	if n := e.count(`SELECT (SELECT count(*) FROM run_splits) + (SELECT count(*) FROM run_scores) + (SELECT count(*) FROM gps_segments) + (SELECT count(*) FROM cadence_series)`); n != 0 {
		t.Errorf("古い版の子データが%d行残っている", n)
	}
	st, got = e.json("GET", path, u.access, nil)
	e.want(200, "", st, got)
	if got["score"] != nil || fmt.Sprint(got["splits"]) != "[]" || got["goal"].(object)["duration_s"] != 600.0 {
		t.Errorf("detail = %v", got)
	}
	st, got = e.json("PUT", path, u.access, sampleRun(2))
	if e.want(409, "stale_revision", st, got); got["current_revision"] != 3.0 {
		t.Errorf("current_revision = %v", got["current_revision"])
	}
}

func TestDeletedDataStaysDeleted(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	id := uuid.NewString()
	st, got := e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(1))
	e.want(201, "", st, got)
	for range 2 { // 削除済みでも同じ応答
		st, got = e.json("DELETE", "/v1/runs/"+id+"/gps", u.access, nil)
		e.want(204, "", st, got)
	}
	for _, revision := range []int{1, 2} {
		st, got = e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(revision))
		e.want(200, "", st, got)
		if !strings.Contains(fmt.Sprint(got["skipped"]), "gps_deleted") {
			t.Errorf("revision %d: skipped = %v", revision, got["skipped"])
		}
	}
	if e.count(`SELECT count(*) FROM gps_segments`) != 0 || e.count(`SELECT count(*) FROM run_scores`) != 1 {
		t.Error("GPSログだけが消えた状態になっていない")
	}
	st, got = e.json("GET", "/v1/runs/"+id, u.access, nil)
	if e.want(200, "", st, got); got["gps_deleted_at"] == nil || got["score"] == nil {
		t.Errorf("detail = %v", got)
	}
	for range 2 {
		st, got = e.json("DELETE", "/v1/runs/"+id, u.access, nil)
		e.want(204, "", st, got)
	}
	st, got = e.json("DELETE", "/v1/runs/"+id+"/gps", u.access, nil)
	e.want(404, "not_found", st, got)
	st, got = e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(3))
	e.want(410, "run_deleted", st, got)
	st, got = e.json("GET", "/v1/runs/"+id, u.access, nil)
	e.want(404, "not_found", st, got)
}

func TestOtherUsersAreIsolated(t *testing.T) {
	e := newEnv(t)
	a, b := e.login("a"), e.login("b")
	path := "/v1/runs/" + uuid.NewString()
	st, got := e.json("PUT", path, a.access, sampleRun(1))
	e.want(201, "", st, got)
	st, got = e.json("GET", path, b.access, nil)
	e.want(404, "not_found", st, got)
	st, got = e.json("PUT", path, b.access, sampleRun(9))
	e.want(409, "run_id_unavailable", st, got)
	for _, p := range []string{path, path + "/gps", "/v1/runs/" + uuid.NewString()} {
		st, got = e.json("DELETE", p, b.access, nil)
		e.want(404, "not_found", st, got)
	}
	if e.count(`SELECT count(*) FROM gps_segments`) != 1 {
		t.Error("他人の記録を消せてしまった")
	}
	st, got = e.json("DELETE", path, a.access, nil)
	e.want(204, "", st, got)
	st, got = e.json("DELETE", path, b.access, nil)
	e.want(404, "not_found", st, got)
	st, got = e.json("GET", "/v1/runs", b.access, nil)
	if e.want(200, "", st, got); fmt.Sprint(got["items"]) != "[]" {
		t.Errorf("items = %v", got["items"])
	}
}

func TestPagination(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	for i := range 5 { // 同じ開始時刻でも漏れや重複が出ないこと
		r := sampleRun(1)
		if i > 2 {
			r["started_at"] = "2026-12-30T21:00:00.123456Z"
		}
		st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), u.access, r)
		e.want(201, "", st, got)
	}
	seen, last, cursor := map[string]bool{}, "9", ""
	for pages := 1; ; pages++ {
		st, got := e.json("GET", "/v1/runs?limit=2"+cursor, u.access, nil)
		e.want(200, "", st, got)
		for _, it := range got["items"].([]any) {
			item := it.(object)
			at := item["started_at"].(string)
			if seen[item["id"].(string)] || at > last {
				t.Fatalf("重複か順番違い: %v", item)
			}
			seen[item["id"].(string)], last = true, at
		}
		if got["next_cursor"] == nil {
			if pages != 3 || len(seen) != 5 {
				t.Fatalf("pages=%d seen=%d", pages, len(seen))
			}
			break
		}
		cursor = "&cursor=" + url.QueryEscape(got["next_cursor"].(string))
	}
	for _, q := range []string{"limit=0", "limit=101", "limit=x", "cursor=x"} {
		st, got := e.json("GET", "/v1/runs?"+q, u.access, nil)
		e.want(400, "invalid_request", st, got)
	}
}

func TestInvalidRunsAreRejected(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	gps := func(r object) object { return r["gps"].([]object)[0] }
	for name, change := range map[string]func(object){
		"gpsの書き忘れ":     func(r object) { delete(r, "gps") },
		"scoreの書き忘れ":   func(r object) { delete(r, "score") },
		"距離の書き忘れ":      func(r object) { delete(r, "distance_m") },
		"revisionが0":   func(r object) { r["revision"] = 0 },
		"revisionが大きい": func(r object) { r["revision"] = 1 << 40 },
		"終了が開始より前":     func(r object) { r["ended_at"] = "2026-12-31T20:00:00Z" },
		"時刻帯が不正":       func(r object) { r["time_zone"] = "Mars/Base" },
		"目標が混在":        func(r object) { r["goal"].(object)["duration_s"] = 60 },
		"合計が内訳と違う":     func(r object) { r["score"].(object)["total"] = 70 },
		"GPSの点数が違う":    func(r object) { gps(r)["lat"] = []float64{35.68} },
		"GPSの時刻が戻る":    func(r object) { gps(r)["elapsed_ms"] = []int{0, 2000, 1000} },
		"緯度が範囲外":       func(r object) { gps(r)["lat"] = []float64{35, 35, 91} },
		"心拍数が範囲外":      func(r object) { r["heart_rate"].(object)["bpm"] = []int{120, 5} },
		"区間番号が重複":      func(r object) { r["splits"].([]object)[1]["split_no"] = 1 },
		"型が違う":         func(r object) { r["distance_m"] = "1500" },
	} {
		r := sampleRun(1)
		change(r)
		st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), u.access, r)
		if st != 400 || got["code"] != "invalid_request" || got["errors"] == nil {
			t.Errorf("%s: %d %v", name, st, got)
		}
	}
	st, got := e.json("PUT", "/v1/runs/not-a-uuid", u.access, sampleRun(1))
	e.want(400, "invalid_request", st, got)
	if e.count(`SELECT count(*) FROM runs`) != 0 {
		t.Error("不正な記録が保存された")
	}
}

func TestGzipAndSizeLimit(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	zip := func(b []byte) []byte {
		var buf bytes.Buffer
		w := gzip.NewWriter(&buf)
		w.Write(b)
		w.Close()
		return buf.Bytes()
	}
	body, _ := json.Marshal(sampleRun(1))
	path := "/v1/runs/" + uuid.NewString()
	st, got := e.send("PUT", path, u.access, zip(body), "Content-Encoding", "gzip")
	e.want(201, "", st, got)
	st, got = e.send("PUT", path, u.access, zip(bytes.Repeat([]byte(" "), maxRunBody+1)), "Content-Encoding", "gzip")
	e.want(413, "payload_too_large", st, got)
	st, got = e.send("PUT", path, u.access, body, "Content-Encoding", "gzip")
	e.want(400, "invalid_request", st, got)
}

func TestLoginAndTokens(t *testing.T) {
	e := newEnv(t)
	first := object{"provider": "apple", "id_token": "ok:x", "nonce": "0123456789abcdef", "display_name": " 花子 "}
	st, got := e.json("POST", "/v1/auth/sessions", "", first)
	e.want(201, "", st, got)
	if me := got["me"].(object); me["display_name"] != "花子" || fmt.Sprint(me["identities"]) != "[apple]" || me["heart_rate_consent"] != nil {
		t.Errorf("me = %v", me)
	}
	st, got = e.json("POST", "/v1/auth/sessions", "", first)
	e.want(200, "", st, got)
	first["id_token"] = "bad"
	st, got = e.json("POST", "/v1/auth/sessions", "", first)
	e.want(401, "invalid_id_token", st, got)
	st, got = e.json("POST", "/v1/auth/sessions", "", object{"provider": "x"})
	e.want(400, "invalid_request", st, got)
	st, got = e.json("GET", "/v1/me", "", nil)
	e.want(401, "invalid_token", st, got)

	refresh := func(token string) (int, object) {
		return e.json("POST", "/v1/auth/refresh", "", object{"refresh_token": token})
	}
	u := e.login("a")
	st, got = refresh(u.refresh)
	e.want(200, "", st, got)
	// 応答が届かなかった想定で、猶予内に同じトークンを使う
	st, got = refresh(u.refresh)
	latest := e.want(200, "", st, got)["refresh_token"].(string)
	// 猶予後に使われたら、最新のトークンとアクセストークンも無効にする
	e.exec(`UPDATE auth_sessions SET rotated_at = now() - interval '61 seconds'`)
	st, got = refresh(u.refresh)
	e.want(401, "session_revoked", st, got)
	st, got = refresh(latest)
	e.want(401, "session_revoked", st, got)
	st, got = e.json("GET", "/v1/me", u.access, nil)
	e.want(401, "session_revoked", st, got)

	u = e.login("a")
	e.exec(`UPDATE auth_sessions SET expires_at = now() WHERE user_id = $1`, u.userID)
	st, got = refresh(u.refresh)
	e.want(401, "session_revoked", st, got)

	u = e.login("a")
	st, got = e.json("POST", "/v1/auth/logout", u.access, nil)
	e.want(204, "", st, got)
	st, got = e.json("GET", "/v1/me", u.access, nil)
	e.want(401, "session_revoked", st, got)
}

func TestConcurrentRequests(t *testing.T) {
	e := newEnv(t)
	const n = 20
	parallel := func(f func(i int)) {
		var wg sync.WaitGroup
		for i := range n {
			wg.Go(func() { f(i) })
		}
		wg.Wait()
	}
	var mu sync.Mutex
	statuses := map[int]int{}
	record := func(st int) { mu.Lock(); statuses[st]++; mu.Unlock() }

	// 初回ログインが重なっても、ユーザーは1人だけ
	parallel(func(int) {
		st, _ := e.json("POST", "/v1/auth/sessions", "", object{"provider": "google", "id_token": "ok:same", "nonce": "0123456789abcdef"})
		record(st)
	})
	if statuses[201] != 1 || statuses[200] != n-1 || e.count(`SELECT count(*) FROM users`) != 1 {
		t.Fatalf("login statuses = %v", statuses)
	}
	u := e.login("same")

	// 同じ走行を同時に送っても1件
	clear(statuses)
	path := "/v1/runs/" + uuid.NewString()
	parallel(func(int) { st, _ := e.json("PUT", path, u.access, sampleRun(1)); record(st) })
	if statuses[201] != 1 || statuses[200] != n-1 || e.count(`SELECT count(*) FROM run_splits`) != 3 {
		t.Fatalf("put statuses = %v", statuses)
	}

	// 保存・走行の削除・同意の撤回が重なっても、消したものは残らず、サーバーエラーも出ない
	for range 15 {
		clear(statuses)
		e.consent(u, "1")
		kept, gone := uuid.NewString(), uuid.NewString()
		for _, id := range []string{kept, gone} {
			st, got := e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(1))
			e.want(201, "", st, got)
		}
		parallel(func(i int) {
			switch i {
			case 5:
				st, _ := e.json("DELETE", "/v1/runs/"+gone, u.access, nil)
				record(st)
			case 6:
				st, _ := e.json("DELETE", "/v1/me/consents/heart-rate", u.access, nil)
				record(st)
			case 7:
				st, _ := e.json("DELETE", "/v1/runs/"+kept+"/gps", u.access, nil)
				record(st)
			default:
				id := kept
				if i%2 == 0 {
					id = gone
				}
				st, _ := e.json("PUT", "/v1/runs/"+id, u.access, sampleRun(i+2))
				record(st)
			}
		})
		if statuses[500] != 0 || statuses[204] != 3 {
			t.Fatalf("statuses = %v", statuses)
		}
		if e.count(`SELECT count(*) FROM runs WHERE id = $1`, gone) != 0 {
			t.Fatal("削除した走行が復活した")
		}
		if e.count(`SELECT count(*) FROM heart_rate_series`) != 0 {
			t.Fatal("同意の撤回後に心拍数が残った")
		}
		if e.count(`SELECT count(*) FROM gps_segments WHERE run_id = $1`, kept) != 0 {
			t.Fatal("削除したGPSログが復活した")
		}
	}
}

func TestTwoHourRun(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	const n = 7200
	ms, lat, lon, alt, acc := make([]int, n), make([]float64, n), make([]float64, n), make([]float64, n), make([]float64, n)
	for i := range n {
		ms[i], lat[i], lon[i], alt[i], acc[i] = i*1000, 35.68+float64(i%7)*1e-6, 139.7+float64(i)*3e-5, 10, 5
	}
	r := sampleRun(1)
	r["gps"] = []object{{"segment_no": 1, "source_device": "watch", "is_filled": false, "elapsed_ms": ms, "lat": lat, "lon": lon, "altitude_m": alt, "accuracy_m": acc}}
	start := time.Now()
	st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), u.access, r)
	e.want(201, "", st, got)
	t.Logf("2時間分の保存: %v", time.Since(start))
	if e.count(`SELECT ST_NPoints(path) FROM gps_segments`) != n {
		t.Error("点の数が違う")
	}
}

func TestHeartRateConsent(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("a"), e.login("b")
	path := "/v1/runs/" + uuid.NewString()
	heartRates := func() int { return e.count(`SELECT count(*) FROM heart_rate_series`) }

	// 同意する前の分は保存せず、同意後に版を上げて送ると保存する
	st, got := e.json("PUT", path, u.access, sampleRun(1))
	e.want(201, "", st, got)
	if !strings.Contains(fmt.Sprint(got["skipped"]), "consent_required") || heartRates() != 0 {
		t.Fatalf("skipped = %v", got["skipped"])
	}
	first := e.consent(u, "1")
	st, got = e.json("PUT", path, u.access, sampleRun(2))
	if e.want(200, "", st, got); heartRates() != 1 {
		t.Fatal("同意後に心拍数が保存されない")
	}
	e.consent(other, "1")
	st, got = e.json("PUT", "/v1/runs/"+uuid.NewString(), other.access, sampleRun(1))
	e.want(201, "", st, got)

	if again := e.consent(u, "1"); again["granted_at"] != first["granted_at"] {
		t.Error("同じ版への再送で同意日時が変わった")
	}
	// 規約の新しい版に同意し直しても、心拍数は残る
	e.consent(u, "2")
	st, got = e.json("GET", "/v1/me", u.access, nil)
	if c := e.want(200, "", st, got)["heart_rate_consent"].(object); c["policy_version"] != "2" || heartRates() != 2 {
		t.Errorf("consent = %v, heart rates = %d", c, heartRates())
	}

	for range 2 { // 撤回済みでも同じ応答
		st, got = e.json("DELETE", "/v1/me/consents/heart-rate", u.access, nil)
		e.want(204, "", st, got)
	}
	if heartRates() != 1 {
		t.Error("撤回した本人の心拍数だけが消えていない")
	}
	st, got = e.json("GET", path, u.access, nil)
	if e.want(200, "", st, got); got["avg_bpm"] != nil || got["score"] == nil {
		t.Errorf("detail = %v", got)
	}
	st, got = e.json("GET", "/v1/me", u.access, nil)
	if e.want(200, "", st, got); got["heart_rate_consent"] != nil {
		t.Errorf("consent = %v", got["heart_rate_consent"])
	}
	if n := e.count(`SELECT count(*) FROM heart_rate_consents WHERE user_id = $1`, u.userID); n != 2 {
		t.Errorf("同意の履歴が%d件", n)
	}
	for _, v := range []string{"", strings.Repeat("あ", 51), "a\x00"} {
		st, got = e.json("PUT", "/v1/me/consents/heart-rate", u.access, object{"policy_version": v})
		e.want(400, "invalid_request", st, got)
	}
}

// 版の更新と走行の保存が重なっても、同意があるのに心拍数を落とさない。
func TestConsentUpgradeDuringUpload(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	e.consent(u, "0")
	for round := range 20 {
		var wg sync.WaitGroup
		for i := range 12 {
			wg.Go(func() {
				if i%4 == 0 {
					st, got := e.json("PUT", "/v1/me/consents/heart-rate", u.access, object{"policy_version": fmt.Sprint(round + 1)})
					if st != 200 {
						t.Errorf("consent: %d %v", st, got)
					}
					return
				}
				st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), u.access, sampleRun(1))
				if st != 201 || fmt.Sprint(got["skipped"]) != "[]" {
					t.Errorf("put: %d %v", st, got)
				}
			})
		}
		wg.Wait()
	}
	if e.count(`SELECT count(*) FROM heart_rate_series`) != 180 || e.count(`SELECT count(*) FROM heart_rate_consents`) != 21 {
		t.Error("心拍数か同意の件数が違う")
	}
}

func TestRunSeries(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("a"), e.login("b")
	e.consent(u, "1")
	path := "/v1/runs/" + uuid.NewString()
	sent := sampleRun(1)
	gps := sent["gps"].([]object)
	gps[0]["accuracy_m"] = []float64{5.1, 4.7, 6.3}
	sent["gps"] = append(gps, object{"segment_no": 2, "source_device": "iphone", "is_filled": true,
		"elapsed_ms": []int{4001, 5999}, "lat": []float64{-35.123456789, 35}, "lon": []float64{-139.7, 139.7},
		"altitude_m": []float64{-3.5, 0}, "accuracy_m": []float64{8, 9}})
	st, got := e.json("PUT", path, u.access, sent)
	e.want(201, "", st, got)

	// 送った時系列が、値も順番も変わらずに戻ること。Goのクライアントは圧縮応答を自動で展開する
	want, _ := json.Marshal(object{"gps": sent["gps"], "cadence": sent["cadence"], "heart_rate": sent["heart_rate"]})
	var wantBody object
	json.Unmarshal(want, &wantBody)
	for _, encoding := range []string{"", "identity"} {
		var header []string
		if encoding != "" {
			header = []string{"Accept-Encoding", encoding}
		}
		st, got = e.send("GET", path+"/series", u.access, nil, header...)
		if e.want(200, "", st, got); !reflect.DeepEqual(got, wantBody) {
			t.Errorf("series =\n%v\nwant\n%v", got, wantBody)
		}
	}
	req, _ := http.NewRequest("GET", e.url+path+"/series", nil)
	req.Header.Set("Authorization", "Bearer "+u.access)
	req.Header.Set("Accept-Encoding", "gzip")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.Header.Get("Content-Encoding") != "gzip" {
		t.Error("応答が圧縮されていない")
	}

	st, got = e.json("GET", path+"/series", other.access, nil)
	e.want(404, "not_found", st, got)
	st, _ = e.json("DELETE", path+"/gps", u.access, nil)
	e.want(204, "", st, nil)
	st, _ = e.json("DELETE", "/v1/me/consents/heart-rate", u.access, nil)
	e.want(204, "", st, nil)
	st, got = e.json("GET", path+"/series", u.access, nil)
	if e.want(200, "", st, got); len(got) != 3 || got["gps"] != nil || got["heart_rate"] != nil || got["cadence"] == nil {
		t.Errorf("series = %v", got)
	}
}

func TestStats(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("a"), e.login("b")
	add := func(who login, start, zone string, distance, ms int) {
		t.Helper()
		r := sampleRun(1)
		r["started_at"], r["ended_at"], r["time_zone"], r["distance_m"], r["moving_ms"] = start, "2027-02-01T00:00:00Z", zone, distance, ms
		st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), who.access, r)
		e.want(201, "", st, got)
	}
	add(u, "2026-12-27T14:59:00Z", "Asia/Tokyo", 9000, 9000)         // 12/27（日）
	add(u, "2026-12-27T15:00:00Z", "Asia/Tokyo", 1000, 300000)       // 12/28（月）
	add(u, "2026-12-31T21:00:00Z", "Asia/Tokyo", 3000, 1200000)      // 1/1
	add(u, "2027-01-01T04:00:00Z", "America/New_York", 2000, 600000) // 現地では12/31
	add(u, "2027-01-11T00:00:00Z", "Asia/Tokyo", 5000, 1500000)      // 1/11（月）
	add(other, "2027-01-01T00:00:00Z", "Asia/Tokyo", 7000, 1500000)
	stats := func(q string) string {
		t.Helper()
		st, got := e.json("GET", "/v1/stats?"+q, u.access, nil)
		var out []string
		for _, b := range e.want(200, "", st, got)["buckets"].([]any) {
			b := b.(object)
			out = append(out, fmt.Sprint(b["start_date"], " ", b["run_count"], " ", b["distance_m"], " ", b["moving_ms"], " ", b["avg_pace_s"]))
		}
		return strings.Join(out, " | ")
	}
	for q, want := range map[string]string{
		"unit=week&from=2026-12-28&to=2027-01-11":  "2026-12-28 3 6000 2.1e+06 350 | 2027-01-04 0 0 0 <nil> | 2027-01-11 1 5000 1.5e+06 300",
		"unit=month&from=2026-12-28&to=2027-01-01": "2026-12-01 2 3000 900000 300 | 2027-01-01 1 3000 1.2e+06 400",
		"unit=year&from=2026-01-01&to=2027-12-31":  "2026-01-01 3 12000 909000 75.75 | 2027-01-01 2 8000 2.7e+06 337.5",
	} {
		if got := stats(q); got != want {
			t.Errorf("%s\n got %s\nwant %s", q, got, want)
		}
	}
	// 200期間は許可し、201期間は断る
	if n := strings.Count(stats("unit=week&from=2023-01-02&to=2026-11-01"), "|") + 1; n != 200 {
		t.Errorf("%d期間", n)
	}
	for _, q := range []string{"unit=week&from=2023-01-02&to=2026-11-02", "unit=day&from=2026-01-01&to=2026-01-02", "unit=week&from=2026-01-02&to=2026-01-01",
		"unit=week&from=2026-02-30&to=2026-03-01", "unit=week&to=2026-01-01", "unit=year&from=0001-01-01&to=0001-01-02"} {
		st, got := e.json("GET", "/v1/stats?"+q, u.access, nil)
		if st != 400 || got["code"] != "invalid_request" {
			t.Errorf("%s: %d %v", q, st, got)
		}
	}
}

func TestUpdateMe(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("a"), e.login("b")
	for _, tc := range []struct {
		body object
		want string
	}{
		{object{"display_name": " 太郎 "}, "太郎 <nil>"},
		{object{"default_target_pace_s": 330}, "太郎 330"},
		{object{"display_name": "次郎"}, "次郎 330"},
		{object{"default_target_pace_s": nil}, "次郎 <nil>"},
	} {
		st, got := e.json("PATCH", "/v1/me", u.access, tc.body)
		e.want(200, "", st, got)
		if s := fmt.Sprint(got["display_name"], " ", got["default_target_pace_s"]); s != tc.want {
			t.Errorf("%v: %s", tc.body, s)
		}
	}
	for _, body := range []object{{}, {"display_name": nil}, {"display_name": "  "}, {"display_name": strings.Repeat("あ", 51)},
		{"default_target_pace_s": 119}, {"default_target_pace_s": "330"}, {"display_name": "三郎", "default_target_pace_s": 1801}} {
		st, got := e.json("PATCH", "/v1/me", u.access, body)
		if st != 400 || got["code"] != "invalid_request" {
			t.Errorf("%v: %d %v", body, st, got)
		}
	}
	st, got := e.json("GET", "/v1/me", u.access, nil)
	if e.want(200, "", st, got); got["display_name"] != "次郎" {
		t.Errorf("不正な変更が保存された: %v", got)
	}
	st, got = e.json("GET", "/v1/me", other.access, nil)
	if e.want(200, "", st, got); got["display_name"] != "ランナー" {
		t.Errorf("他人の名前が変わった: %v", got)
	}
}

func TestDeleteAccount(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("hanako"), e.login("taro")
	second := e.login("hanako") // 別の端末
	var runID string
	for _, who := range []login{u, other} {
		e.consent(who, "1")
		st, got := e.send("PUT", "/v1/me/avatar", who.access, testImage(8, 8, true))
		e.want(200, "", st, got)
		for i := range 2 {
			id := uuid.NewString()
			st, got := e.json("PUT", "/v1/runs/"+id, who.access, sampleRun(1))
			e.want(201, "", st, got)
			if i == 0 && who == u {
				runID = id
			}
		}
	}
	e.follow(u, other)
	e.follow(other, u)
	gone := uuid.NewString()
	st, got := e.json("PUT", "/v1/runs/"+gone, u.access, sampleRun(1))
	e.want(201, "", st, got)
	st, got = e.json("DELETE", "/v1/runs/"+gone, u.access, nil)
	e.want(204, "", st, got)

	for _, body := range []any{object{}, object{"confirm": false}, object{"confirm": "true"}} {
		st, got = e.json("POST", "/v1/me/deletion", u.access, body)
		e.want(400, "invalid_request", st, got)
	}
	st, got = e.json("POST", "/v1/me/deletion", "", object{"confirm": true})
	e.want(401, "invalid_token", st, got)
	if e.count(`SELECT count(*) FROM users`) != 2 {
		t.Fatal("確認なしで削除された")
	}
	for range 2 { // 応答が届かずに送り直した場合も成功
		st, got = e.json("POST", "/v1/me/deletion", u.access, object{"confirm": true})
		e.want(204, "", st, got)
	}

	// 本人の行はどの表にも残らず、ほかの人の行は減らない
	for table, want := range map[string]int{
		"users": 1, "auth_identities": 1, "auth_sessions": 1, "heart_rate_consents": 1, "runs": 2, "run_splits": 6, "run_scores": 2,
		"gps_segments": 2, "cadence_series": 2, "heart_rate_series": 2, "deleted_runs": 0, "user_avatars": 1, "follows": 0,
	} {
		if n := e.count(`SELECT count(*) FROM ` + table); n != want {
			t.Errorf("%s = %d, want %d", table, n, want)
		}
	}
	// 新しい表を足したときに、上の確認から漏れないようにする
	if n := e.count(`SELECT count(*) FROM pg_tables WHERE schemaname = 'public' AND tablename <> 'spatial_ref_sys'`); n != 13 {
		t.Errorf("表が%d個ある。上の一覧も更新すること", n)
	}
	for _, who := range []login{u, second} {
		st, got = e.json("GET", "/v1/me", who.access, nil)
		e.want(401, "session_revoked", st, got)
		st, got = e.json("POST", "/v1/auth/refresh", "", object{"refresh_token": who.refresh})
		e.want(401, "session_revoked", st, got)
	}

	// 登録し直すと別のユーザーになり、端末に残した同じ記録をもう一度保存できる
	again := e.login("hanako")
	if again.userID == u.userID {
		t.Fatal("同じユーザーIDが使われた")
	}
	st, got = e.json("PUT", "/v1/runs/"+runID, again.access, sampleRun(1))
	e.want(201, "", st, got)

	// ログアウトしただけのトークンでは削除できない
	st, got = e.json("POST", "/v1/auth/logout", other.access, nil)
	e.want(204, "", st, got)
	st, got = e.json("POST", "/v1/me/deletion", other.access, object{"confirm": true})
	e.want(401, "session_revoked", st, got)
}

func TestDeleteAppleAccount(t *testing.T) {
	e := newEnv(t)
	st, got := e.json("POST", "/v1/auth/sessions", "", object{"provider": "apple", "id_token": "ok:a", "nonce": "0123456789abcdef"})
	token := e.want(201, "", st, got)["tokens"].(object)["access_token"].(string)
	st, got = e.json("POST", "/v1/me/deletion", token, object{"confirm": true})
	e.want(400, "invalid_request", st, got)
	st, got = e.json("POST", "/v1/me/deletion", token, object{"confirm": true, "apple_authorization_code": "code"})
	e.want(204, "", st, got)
	if e.count(`SELECT count(*) FROM users`) != 0 {
		t.Fatal("ユーザーが残った")
	}
}

// 保存、削除、同意の変更、ログインと重なっても、データが残らず、サーバーエラーも出ない。
func TestDeleteAccountDuringOtherRequests(t *testing.T) {
	e := newEnv(t)
	for round := range 25 {
		u := e.login(fmt.Sprint("user", round))
		e.consent(u, "1")
		ids := make([]string, 6)
		for i := range ids {
			ids[i] = uuid.NewString()
			if i < 4 {
				st, got := e.json("PUT", "/v1/runs/"+ids[i], u.access, sampleRun(1))
				e.want(201, "", st, got)
			}
		}
		requests := []func() (int, object){
			func() (int, object) {
				return e.json("POST", "/v1/me/deletion", u.access, object{"confirm": true})
			},
			func() (int, object) { return e.json("PUT", "/v1/runs/"+ids[0], u.access, sampleRun(2)) },
			func() (int, object) { return e.json("DELETE", "/v1/runs/"+ids[1], u.access, nil) },
			func() (int, object) { return e.json("DELETE", "/v1/runs/"+ids[2], u.access, nil) },
			func() (int, object) { return e.json("DELETE", "/v1/runs/"+ids[3]+"/gps", u.access, nil) },
			func() (int, object) { return e.json("PUT", "/v1/runs/"+ids[4], u.access, sampleRun(1)) },
			func() (int, object) { return e.json("PUT", "/v1/runs/"+ids[5], u.access, sampleRun(1)) },
			func() (int, object) {
				return e.json("PUT", "/v1/me/consents/heart-rate", u.access, object{"policy_version": "2"})
			},
			func() (int, object) { return e.json("DELETE", "/v1/me/consents/heart-rate", u.access, nil) },
			func() (int, object) { return e.json("PATCH", "/v1/me", u.access, object{"display_name": "x"}) },
			func() (int, object) { return e.send("PUT", "/v1/me/avatar", u.access, testImage(8, 8, false)) },
			func() (int, object) { return e.json("DELETE", "/v1/me/avatar", u.access, nil) },
			func() (int, object) {
				return e.json("POST", "/v1/auth/refresh", "", object{"refresh_token": u.refresh})
			},
		}
		statuses := make([]int, len(requests))
		var wg sync.WaitGroup
		for i, f := range requests {
			wg.Go(func() {
				time.Sleep(time.Duration((round*7+i*3)%5) * time.Millisecond) // 重なり方を変える
				var got object
				if statuses[i], got = f(); statuses[i] >= 500 {
					t.Errorf("round %d, request %d: %d %v", round, i, statuses[i], got)
				}
			})
		}
		wg.Wait()
		if statuses[0] != 204 {
			t.Fatalf("deletion = %d", statuses[0])
		}
		if n := e.count(`SELECT (SELECT count(*) FROM users) + (SELECT count(*) FROM runs) + (SELECT count(*) FROM gps_segments) + (SELECT count(*) FROM deleted_runs)`); n != 0 {
			t.Fatalf("round %d: %d行が残った", round, n)
		}
	}
}
