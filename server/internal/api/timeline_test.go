package api

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/google/uuid"
)

// longRun は、北へ 2km まっすぐ走った記録。
func longRun(startedAt string) object {
	var ms []int
	var lat, lon, alt, acc []float64
	for i := range 201 {
		ms, lat, lon = append(ms, i*3600), append(lat, 35.68+float64(i)*10/111195), append(lon, 139.7)
		alt, acc = append(alt, 10), append(acc, 5)
	}
	r := sampleRun(1)
	r["started_at"], r["ended_at"] = startedAt, strings.Replace(startedAt, ":00:00Z", ":12:00Z", 1)
	r["gps"] = []object{{"segment_no": 1, "source_device": "watch", "is_filled": false,
		"elapsed_ms": ms, "lat": lat, "lon": lon, "altitude_m": alt, "accuracy_m": acc}}
	return r
}

func TestTimeline(t *testing.T) {
	e := newEnv(t)
	a, b := e.login("a"), e.login("b")
	e.consent(a, "1")
	e.follow(b, a)
	timeline := func(query string) ([]any, any) {
		t.Helper()
		st, got := e.json("GET", "/v1/timeline"+query, b.access, nil)
		e.want(200, "", st, got)
		return got["items"].([]any), got["next_cursor"]
	}
	if items, next := timeline(""); len(items) != 0 || next != nil {
		t.Fatalf("記録がないのに%v", items)
	}

	ids := []string{uuid.NewString(), uuid.NewString(), uuid.NewString()}
	for i, u := range []login{a, b, a} {
		st, got := e.json("PUT", "/v1/runs/"+ids[i], u.access, longRun(fmt.Sprintf("2026-12-0%dT00:00:00Z", i+1)))
		e.want(201, "", st, got)
	}
	// 他人の記録も含めて新しい順。続きも重複なく読める
	first, next := timeline("?limit=2")
	rest, end := timeline("?limit=2&cursor=" + next.(string))
	items := append(first, rest...)
	if len(items) != 3 || end != nil {
		t.Fatalf("items = %v", items)
	}
	for i, item := range items {
		if item.(object)["run_id"] != ids[2-i] {
			t.Errorf("%d件目 = %v", i, item)
		}
	}
	post := items[0].(object)
	if post["user"].(object)["id"] != a.userID || post["score_total"] != 86.0 || post["avg_pace_s"] != 378.0 || post["started_at"] != "2026-12-03T00:00:00Z" {
		t.Errorf("post = %v", post)
	}
	// 健康情報は、項目の名前も値も出さない
	if raw, _ := json.Marshal(items); bytes.Contains(raw, []byte("bpm")) || bytes.Contains(raw, []byte("heart")) {
		t.Errorf("心拍数が見えている: %s", raw)
	}
	line := post["route"].([]any)[0].([]any)
	if south, north := line[0].([]any)[0].(float64), line[len(line)-1].([]any)[0].(float64); south < 35.68+200/111195. || north > 35.68+1800/111195. {
		t.Errorf("端が見えている: %v から %v", south, north)
	}
	// 本人にだけは、出発地から到着地まで全体を見せる
	st, got := e.json("GET", "/v1/timeline", a.access, nil)
	e.want(200, "", st, got)
	own := got["items"].([]any)[0].(object)
	line = own["route"].([]any)[0].([]any)
	if south, north := line[0].([]any)[0].(float64), line[len(line)-1].([]any)[0].(float64); own["run_id"] != ids[2] || south != 35.68 || north < 35.68+1990/111195. {
		t.Errorf("本人に見せるルート = %v から %v", south, north)
	}

	// GPS ログを消すとルートだけが、記録を消すと投稿が消える
	st, got = e.json("DELETE", "/v1/runs/"+ids[2]+"/gps", a.access, nil)
	e.want(204, "", st, got)
	st, got = e.json("DELETE", "/v1/runs/"+ids[0], a.access, nil)
	e.want(204, "", st, got)
	items, _ = timeline("")
	if len(items) != 2 || items[0].(object)["route"] != nil || items[1].(object)["route"] == nil {
		t.Errorf("消した後 = %v", items)
	}

	for _, q := range []string{"?limit=0", "?limit=51", "?cursor=x"} {
		st, got = e.json("GET", "/v1/timeline"+q, b.access, nil)
		e.want(400, "invalid_request", st, got)
	}
	st, got = e.json("GET", "/v1/timeline", "", nil)
	e.want(401, "invalid_token", st, got)
}

func TestTimelineAvatar(t *testing.T) {
	e := newEnv(t)
	a, b := e.login("a"), e.login("b")
	e.follow(b, a)
	st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), a.access, longRun("2026-12-01T00:00:00Z"))
	e.want(201, "", st, got)
	url := func() any {
		t.Helper()
		st, got := e.json("GET", "/v1/timeline", b.access, nil)
		return e.want(200, "", st, got)["items"].([]any)[0].(object)["user"].(object)["avatar_url"]
	}
	if url() != nil {
		t.Fatal("設定する前から画像がある")
	}
	st, got = e.json("GET", "/v1/users/"+a.userID+"/avatar", b.access, nil)
	e.want(404, "not_found", st, got)
	image := testImage(64, 64, false)
	st, got = e.send("PUT", "/v1/me/avatar", a.access, image)
	e.want(200, "", st, got)

	req, _ := http.NewRequest("GET", e.url+url().(string), nil)
	req.Header.Set("Authorization", "Bearer "+b.access)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if data, _ := io.ReadAll(res.Body); res.StatusCode != 200 || !bytes.Equal(data, image) {
		t.Errorf("%d, %dバイト", res.StatusCode, len(data))
	}
	st, got = e.json("GET", "/v1/users/"+a.userID+"/avatar", "", nil)
	e.want(401, "invalid_token", st, got)
	st, got = e.json("GET", "/v1/users/x/avatar", b.access, nil)
	e.want(400, "invalid_request", st, got)
}
