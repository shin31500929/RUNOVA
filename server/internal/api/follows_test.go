package api

import (
	"fmt"
	"net/url"
	"testing"

	"github.com/google/uuid"
)

// follow は、申請から承認までを済ませる。
func (e *env) follow(follower, followee login) {
	e.t.Helper()
	st, got := e.json("PUT", "/v1/users/"+followee.userID+"/follow", follower.access, nil)
	e.want(200, "", st, got)
	st, got = e.json("PUT", "/v1/me/followers/"+follower.userID, followee.access, nil)
	e.want(204, "", st, got)
}

func (e *env) posts(u login) int {
	e.t.Helper()
	st, got := e.json("GET", "/v1/timeline", u.access, nil)
	return len(e.want(200, "", st, got)["items"].([]any))
}

// follows は、申請、フォロワー、フォロー中の人数を返す。
func (e *env) follows(u login) string {
	e.t.Helper()
	st, got := e.json("GET", "/v1/me/follows", u.access, nil)
	e.want(200, "", st, got)
	return fmt.Sprint(len(got["requests"].([]any)), len(got["followers"].([]any)), len(got["following"].([]any)))
}

func TestOnlyApprovedFollowersSeeRuns(t *testing.T) {
	e := newEnv(t)
	a, b, c := e.login("a"), e.login("b"), e.login("c")
	st, got := e.json("PUT", "/v1/runs/"+uuid.NewString(), a.access, longRun("2026-12-01T00:00:00Z"))
	e.want(201, "", st, got)
	check := func(step string, wantB int, followsA, followsB string) {
		t.Helper()
		if n := e.posts(b); n != wantB {
			t.Errorf("%s: bに%d件見える", step, n)
		}
		if e.posts(a) != 1 || e.posts(c) != 0 {
			t.Errorf("%s: 本人か、関係のない人の見え方が違う", step)
		}
		if x, y := e.follows(a), e.follows(b); x != followsA || y != followsB {
			t.Errorf("%s: follows = %s, %s", step, x, y)
		}
	}
	follow, approve := "/v1/users/"+a.userID+"/follow", "/v1/me/followers/"+b.userID
	check("最初", 0, "0 0 0", "0 0 0")

	// 申請がないのに承認できない
	st, got = e.json("PUT", approve, a.access, nil)
	e.want(404, "not_found", st, got)
	for range 2 {
		st, got = e.json("PUT", follow, b.access, nil)
		if e.want(200, "", st, got); got["follow_status"] != "requested" {
			t.Errorf("status = %v", got)
		}
	}
	check("申請", 0, "1 0 0", "0 0 0")

	// 申請した本人は、自分で承認できない
	st, got = e.json("PUT", "/v1/me/followers/"+a.userID, b.access, nil)
	e.want(404, "not_found", st, got)
	check("自分で承認", 0, "1 0 0", "0 0 0")

	for range 2 {
		st, got = e.json("PUT", approve, a.access, nil)
		e.want(204, "", st, got)
	}
	check("承認", 1, "0 1 0", "0 0 1")
	st, got = e.json("PUT", follow, b.access, nil)
	if e.want(200, "", st, got); got["follow_status"] != "following" {
		t.Errorf("承認後に申請し直すと %v", got)
	}

	// フォロワーを外すと、すぐに見えなくなる
	for range 2 {
		st, got = e.json("DELETE", approve, a.access, nil)
		e.want(204, "", st, got)
	}
	check("外した", 0, "0 0 0", "0 0 0")
	e.follow(b, a)
	st, got = e.json("DELETE", follow, b.access, nil)
	e.want(204, "", st, got)
	check("やめた", 0, "0 0 0", "0 0 0")

	for path, want := range map[string]int{follow: 400, "/v1/users/" + uuid.NewString() + "/follow": 404, "/v1/users/x/follow": 400} {
		st, got = e.json("PUT", path, a.access, nil)
		e.want(want, "", st, got)
	}
}

func TestSearchUsers(t *testing.T) {
	e := newEnv(t)
	a, b, c := e.login("a"), e.login("b"), e.login("c")
	for u, name := range map[login]string{a: "ランナー花子", b: "Taro_100%", c: "taroXY"} {
		st, got := e.json("PATCH", "/v1/me", u.access, object{"display_name": name})
		e.want(200, "", st, got)
	}
	e.follow(a, b)
	search := func(q string) string {
		t.Helper()
		st, got := e.json("GET", "/v1/users?q="+url.QueryEscape(q), a.access, nil)
		names := ""
		for _, item := range e.want(200, "", st, got)["items"].([]any) {
			names += item.(object)["display_name"].(string) + ":" + item.(object)["follow_status"].(string) + " "
		}
		return names
	}
	for q, want := range map[string]string{"TARO": "taroXY:none Taro_100%:following ", "o_": "Taro_100%:following ", "%": "Taro_100%:following ", "花子": "", `\`: ""} {
		if got := search(q); got != want {
			t.Errorf("%q = %q", q, got)
		}
	}
	for _, q := range []string{"", "%20", "%00", "%ff"} {
		st, got := e.json("GET", "/v1/users?q="+q, a.access, nil)
		e.want(400, "invalid_request", st, got)
	}
}
