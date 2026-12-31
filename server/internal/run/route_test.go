package run

import "testing"

func TestPublicRouteHidesBothEnds(t *testing.T) {
	// 出発地を少しずつ変えても、実際の出発地と到着地から 200m 以内は決して見せない
	for i := range 50 {
		home := Point{35.68 + float64(i)*0.000137, 139.75 + float64(i)*0.000211}
		var out []Point
		for m := range 2000 { // 北へ 2km。秒速 1m
			out = append(out, Point{home[0] + float64(m)/111195, home[1]})
		}
		var back []Point // 200m 離れた道を通って、家の近くへ戻る
		for m := range 2000 {
			back = append(back, Point{home[0] + float64(2000-m)/111195, home[1] + 0.0022})
		}
		route := PublicRoute([][]Point{out, back})
		if len(route) != 2 {
			t.Fatalf("%d: 線が%d本", i, len(route))
		}
		n := 0
		for _, line := range route {
			n += len(line)
			for _, p := range line {
				if distance(p, home) < 199 || distance(p, back[len(back)-1]) < 199 {
					t.Fatalf("%d: %vが見えている", i, p)
				}
			}
		}
		if n < 100 || n > maxRoutePoint+10 {
			t.Errorf("%d: 点が%d個", i, n)
		}
	}
}

func TestPublicRouteOfShortOrEmptyRun(t *testing.T) {
	if r := PublicRoute([][]Point{{{35, 139}, {35.001, 139}}}); r != nil {
		t.Errorf("近所だけの走行 = %v", r)
	}
	if r := OwnRoute([][]Point{{{35, 139}, {35.00001, 139}, {35.001, 139}}}); len(r) != 1 || len(r[0]) != 2 || r[0][0] != (Point{35, 139}) {
		t.Errorf("本人に見せる近所だけの走行 = %v", r)
	}
	if r := OwnRoute(nil); r != nil {
		t.Errorf("本人に見せる位置なし = %v", r)
	}
	if r := PublicRoute(nil); r != nil {
		t.Errorf("位置なし = %v", r)
	}
}
