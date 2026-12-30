package api

import (
	"bytes"
	"context"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"os"
	"sync"
	"testing"
)

func testImage(width, height int, asPNG bool) []byte {
	var buf bytes.Buffer
	img := image.NewGray(image.Rect(0, 0, width, height))
	if asPNG {
		png.Encode(&buf, img)
	} else {
		jpeg.Encode(&buf, img, nil)
	}
	return buf.Bytes()
}

// avatar は画像をそのまま受け取る。なければ data は nil。
func (e *env) avatar(token string) (contentType string, data []byte) {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.url+"/v1/me/avatar", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer res.Body.Close()
	data, _ = io.ReadAll(res.Body)
	switch res.StatusCode {
	case 200:
		return res.Header.Get("Content-Type"), data
	case 404:
		return "", nil
	}
	e.t.Fatalf("avatar: %d %s", res.StatusCode, data)
	return "", nil
}

func TestAvatar(t *testing.T) {
	e := newEnv(t)
	u, other := e.login("a"), e.login("b")
	url := func() any {
		t.Helper()
		st, got := e.json("GET", "/v1/me", u.access, nil)
		return e.want(200, "", st, got)["avatar_url"]
	}
	if _, data := e.avatar(u.access); data != nil || url() != nil {
		t.Fatal("設定する前から画像がある")
	}

	// 種類は送られた Content-Type ではなく中身で決め、変えるたびに URL も変わる
	seen := map[any]bool{nil: true}
	for _, tc := range []struct {
		body []byte
		want string
	}{{testImage(512, 512, false), "image/jpeg"}, {testImage(maxAvatarSide, 1, true), "image/png"}, {testImage(512, 512, false), "image/jpeg"}} {
		st, got := e.send("PUT", "/v1/me/avatar", u.access, tc.body, "Content-Type", "text/html")
		e.want(200, "", st, got)
		if seen[got["avatar_url"]] || got["avatar_url"] != url() {
			t.Errorf("avatar_url = %v", got["avatar_url"])
		}
		seen[got["avatar_url"]] = true
		if contentType, data := e.avatar(u.access); contentType != tc.want || !bytes.Equal(data, tc.body) {
			t.Errorf("Content-Type = %s, %dバイト", contentType, len(data))
		}
	}
	if _, data := e.avatar(other.access); data != nil {
		t.Error("他人に画像が見える")
	}
	st, got := e.json("GET", "/v1/me/avatar", "", nil)
	e.want(401, "invalid_token", st, got)

	// 断った画像で、前の画像を消さない
	before := url()
	for name, body := range map[string][]byte{
		"空": nil, "画像ではない": []byte("<svg xmlns='http://www.w3.org/2000/svg'/>"), "大きすぎる縦横": testImage(maxAvatarSide+1, 1, true),
	} {
		if st, got := e.send("PUT", "/v1/me/avatar", u.access, body); st != 400 || got["code"] != "invalid_request" {
			t.Errorf("%s: %d %v", name, st, got)
		}
	}
	limit := append(testImage(8, 8, false), make([]byte, maxAvatarBody)...)
	st, got = e.send("PUT", "/v1/me/avatar", u.access, limit[:maxAvatarBody+1])
	e.want(413, "payload_too_large", st, got)
	if url() != before {
		t.Error("断った画像で URL が変わった")
	}
	st, got = e.send("PUT", "/v1/me/avatar", u.access, limit[:maxAvatarBody])
	e.want(200, "", st, got)

	for range 2 { // 画像がなくても同じ応答
		st, got = e.json("DELETE", "/v1/me/avatar", u.access, nil)
		e.want(204, "", st, got)
		if _, data := e.avatar(u.access); data != nil || url() != nil {
			t.Error("消した画像が残っている")
		}
	}
}

// 同時に変えても、サーバーエラーにならず、URL の有無と画像の有無がそろう。
func TestConcurrentAvatarChanges(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	for range 10 {
		var wg sync.WaitGroup
		for i := range 8 {
			wg.Go(func() {
				var st int
				var got object
				if i%2 == 0 {
					st, got = e.send("PUT", "/v1/me/avatar", u.access, testImage(8, 8, false))
				} else {
					st, got = e.json("DELETE", "/v1/me/avatar", u.access, nil)
				}
				if st >= 300 {
					t.Errorf("%d %v", st, got)
				}
			})
		}
		wg.Wait()
		if e.count(`SELECT count(*) FROM users WHERE avatar_key IS NOT NULL`) != e.count(`SELECT count(*) FROM user_avatars`) {
			t.Fatal("URL と画像が食い違っている")
		}
	}
}

// 前の版で作った DB に db/upgrade.sql を何度実行しても、データを残したまま画像を使える。
func TestUpgradeKeepsData(t *testing.T) {
	e := newEnv(t)
	u := e.login("a")
	e.exec(`DROP TABLE user_avatars`)
	upgrade, err := os.ReadFile("../../../db/upgrade.sql")
	if err != nil {
		t.Fatal(err)
	}
	for range 2 {
		conn, err := e.db.Acquire(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		_, err = conn.Conn().PgConn().Exec(context.Background(), string(upgrade)).ReadAll()
		conn.Release()
		if err != nil {
			t.Fatal(err)
		}
		st, got := e.send("PUT", "/v1/me/avatar", u.access, testImage(8, 8, false))
		e.want(200, "", st, got)
	}
	if _, data := e.avatar(u.access); data == nil || e.count(`SELECT count(*) FROM users`) != 1 {
		t.Error("データが残っていない")
	}
}
