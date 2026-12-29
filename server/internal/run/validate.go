package run

import (
	"fmt"
	"math"
	"time"
	_ "time/tzdata" // 実行環境に時刻帯データがなくても検証できるようにする
)

type FieldError struct {
	Field   string `json:"field"`
	Message string `json:"message"`
}

type checker struct{ errs []FieldError }

func (c *checker) check(ok bool, field, message string) {
	if !ok {
		c.errs = append(c.errs, FieldError{field, message})
	}
}

func isDevice(s string) bool { return s == "iphone" || s == "watch" }

func between(v *float64, lo, hi float64) bool { return v != nil && *v >= lo && *v <= hi }

func increasing(v []int32, strict bool) bool {
	for i, x := range v {
		if x < 0 || i > 0 && (x < v[i-1] || strict && x == v[i-1]) {
			return false
		}
	}
	return true
}

func all[T int16 | float32 | float64](v []T, lo, hi T) bool {
	for _, x := range v {
		if x < lo || x > hi {
			return false
		}
	}
	return true
}

// Validate は OpenAPI の規則と、DB の制約に当たる条件を確認する。
func (u *Upload) Validate() []FieldError {
	c := &checker{}
	c.check(u.Revision >= 1, "revision", "1以上にしてください")
	c.check(isDevice(u.PrimaryDevice), "primary_device", "iphoneかwatchにしてください")
	c.check(!u.StartedAt.IsZero(), "started_at", "必須です")
	c.check(!u.EndedAt.IsZero() && !u.EndedAt.Before(u.StartedAt), "ended_at", "開始時刻以降にしてください")
	_, err := time.LoadLocation(u.TimeZone)
	c.check(err == nil && u.TimeZone != "" && u.TimeZone != "Local", "time_zone", "IANAの時刻帯名にしてください")
	c.check(u.DistanceM != nil && *u.DistanceM >= 0, "distance_m", "0以上の値が必須です")
	c.check(u.MovingMs != nil && *u.MovingMs >= 0, "moving_ms", "0以上の値が必須です")
	c.check(u.EndReason == "goal_reached" || u.EndReason == "ended_early", "end_reason", "goal_reachedかended_earlyにしてください")
	u.Goal.validate(c)
	c.check(u.Score.Set, "score", "ない場合はnullを送ってください")
	if s := u.Score.Value; s != nil {
		s.validate(c)
	}
	c.check(u.Splits != nil, "splits", "必須です")
	for i, s := range u.Splits {
		f := fmt.Sprintf("splits[%d]", i)
		c.check(s.SplitNo >= 1 && (i == 0 || s.SplitNo > u.Splits[i-1].SplitNo), f+".split_no", "1以上の昇順にしてください")
		c.check(s.DistanceM > 0, f+".distance_m", "0より大きくしてください")
		c.check(s.MovingMs > 0, f+".moving_ms", "0より大きくしてください")
		c.check(s.IsValid != nil, f+".is_valid", "必須です")
	}
	c.check(u.GPS.Set, "gps", "ない場合はnullを送ってください")
	if g := u.GPS.Value; g != nil {
		c.check(len(*g) > 0, "gps", "空の配列ではなくnullを送ってください")
		for i, s := range *g {
			f := fmt.Sprintf("gps[%d]", i)
			c.check(s.SegmentNo >= 1 && (i == 0 || s.SegmentNo > (*g)[i-1].SegmentNo), f+".segment_no", "1以上の昇順にしてください")
			s.validate(c, f)
		}
	}
	c.check(u.Cadence.Set, "cadence", "ない場合はnullを送ってください")
	if s := u.Cadence.Value; s != nil {
		c.check(len(s.ElapsedMs) > 0 && len(s.ElapsedMs) == len(s.SPM), "cadence", "2つの配列を同じ長さにしてください")
		c.check(increasing(s.ElapsedMs, false), "cadence.elapsed_ms", "0以上の昇順にしてください")
		c.check(all(s.SPM, 0, 1000), "cadence.spm", "0から1000にしてください")
	}
	c.check(u.HeartRate.Set, "heart_rate", "ない場合はnullを送ってください")
	if s := u.HeartRate.Value; s != nil {
		c.check(len(s.ElapsedMs) > 0 && len(s.ElapsedMs) == len(s.BPM), "heart_rate", "2つの配列を同じ長さにしてください")
		c.check(increasing(s.ElapsedMs, false), "heart_rate.elapsed_ms", "0以上の昇順にしてください")
		c.check(all(s.BPM, 20, 250), "heart_rate.bpm", "20から250にしてください")
	}
	return c.errs
}

func (g Goal) validate(c *checker) {
	switch g.Type {
	case "distance":
		c.check(g.DistanceM != nil && *g.DistanceM > 0, "goal.distance_m", "0より大きい値が必須です")
		c.check(g.DurationS == nil, "goal.duration_s", "距離目標では送れません")
	case "duration":
		c.check(g.DurationS != nil && *g.DurationS > 0, "goal.duration_s", "0より大きい値が必須です")
		c.check(g.DistanceM == nil, "goal.distance_m", "時間目標では送れません")
	default:
		c.check(false, "goal.type", "distanceかdurationにしてください")
	}
	c.check(g.TargetPaceS >= 120 && g.TargetPaceS <= 1800, "goal.target_pace_s", "120から1800にしてください")
}

func (s Score) validate(c *checker) {
	c.check(s.FormulaVersion >= 1, "score.formula_version", "1以上にしてください")
	pace, goal := between(s.PacePoints, 0, 70), between(s.GoalPoints, 0, 10)
	stability := s.StabilityPoints.Set && (s.StabilityPoints.Value == nil || between(s.StabilityPoints.Value, 0, 20))
	total := s.Total != nil && *s.Total >= 0 && *s.Total <= 100
	c.check(pace, "score.pace_points", "0から70にしてください")
	c.check(stability, "score.stability_points", "0から20、対象外ならnullにしてください")
	c.check(goal, "score.goal_points", "0から10にしてください")
	c.check(total, "score.total", "0から100にしてください")
	if pace && goal && stability && total {
		sum := *s.PacePoints + *s.GoalPoints
		if v := s.StabilityPoints.Value; v != nil {
			sum += *v
		} else {
			sum = sum * 100 / 80
		}
		// 内訳は小数2桁に丸められているため、DB の制約と同じだけ余裕を持たせる
		c.check(math.Abs(float64(*s.Total)-sum) <= 0.52, "score.total", "内訳の合計と一致しません")
	}
}

func (s GPSSegment) validate(c *checker, f string) {
	n := len(s.ElapsedMs)
	c.check(isDevice(s.SourceDevice), f+".source_device", "iphoneかwatchにしてください")
	c.check(s.IsFilled != nil, f+".is_filled", "必須です")
	c.check(n >= 2 && len(s.Lat) == n && len(s.Lon) == n && len(s.AltitudeM) == n && len(s.AccuracyM) == n,
		f, "5つの配列を2点以上の同じ長さにしてください")
	c.check(increasing(s.ElapsedMs, true), f+".elapsed_ms", "必ず増えていくようにしてください")
	c.check(all(s.Lat, -90, 90), f+".lat", "-90から90にしてください")
	c.check(all(s.Lon, -180, 180), f+".lon", "-180から180にしてください")
	c.check(all(s.AltitudeM, -1000, 20000), f+".altitude_m", "-1000から20000にしてください")
	c.check(all(s.AccuracyM, 0, 1e6), f+".accuracy_m", "0以上にしてください")
}
