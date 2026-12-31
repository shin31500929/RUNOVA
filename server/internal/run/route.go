package run

import "math"

// Point は緯度と経度。
type Point [2]float64

const (
	// 自宅などが知られないよう、出発地と到着地のまわりを隠す。
	// 中心を実際の地点にすると、何回分かの線の切れ目から割り出せるため、荒い格子の交点にずらす。
	// ずれは最大で約 160m なので、実際の地点から少なくとも 200m は隠れる
	hiddenRadiusM = 360
	hiddenGridDeg = 0.002
	minSpacingM   = 10.0
	maxRoutePoint = 300
)

// PublicRoute は、ほかの人に見せるルートを作る。出発地と到着地のまわりを除き、点を間引く。
// 見せる部分がなければ nil を返す。
func PublicRoute(segments [][]Point) [][]Point {
	var ends []Point
	for _, s := range segments {
		if len(s) == 0 {
			continue
		}
		if ends == nil {
			ends = []Point{s[0], s[0]}
		}
		ends[1] = s[len(s)-1]
	}
	for i, p := range ends {
		ends[i] = Point{math.Round(p[0]/hiddenGridDeg) * hiddenGridDeg, math.Round(p[1]/hiddenGridDeg) * hiddenGridDeg}
	}
	return thin(segments, max(minSpacingM, length(segments)/maxRoutePoint), func(p Point) bool {
		return distance(p, ends[0]) < hiddenRadiusM || distance(p, ends[1]) < hiddenRadiusM
	})
}

// OwnRoute は、本人にだけ見せるルートを作る。どこも隠さず、点を間引く。
// ほかの人に返すものには、必ず PublicRoute を使う。
func OwnRoute(segments [][]Point) [][]Point {
	return thin(segments, max(minSpacingM, length(segments)/maxRoutePoint), func(Point) bool { return false })
}

func length(segments [][]Point) (total float64) {
	for _, s := range segments {
		for i := 1; i < len(s); i++ {
			total += distance(s[i-1], s[i])
		}
	}
	return total
}

// thin は、hidden の点で線を切り、残りの点を spacing メートルごとに間引く。
func thin(segments [][]Point, spacing float64, hidden func(Point) bool) [][]Point {
	var out [][]Point
	var line []Point
	flush := func() {
		if len(line) > 1 {
			out = append(out, line)
		}
		line = nil
	}
	for _, s := range segments {
		for i, p := range s {
			if hidden(p) {
				flush()
				continue
			}
			p = Point{math.Round(p[0]*1e5) / 1e5, math.Round(p[1]*1e5) / 1e5}
			if len(line) == 0 || distance(line[len(line)-1], p) >= spacing || i == len(s)-1 {
				line = append(line, p)
			}
		}
		flush()
	}
	return out
}

func distance(a, b Point) float64 {
	const m = math.Pi / 180 * 6371008.8
	return math.Hypot((b[0]-a[0])*m, math.Remainder(b[1]-a[1], 360)*m*math.Cos((a[0]+b[0])/2*math.Pi/180))
}
