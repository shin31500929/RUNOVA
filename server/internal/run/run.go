// Package run は走行記録の型と入力規則を持つ。
package run

import (
	"bytes"
	"encoding/json"
	"time"

	"github.com/google/uuid"
)

// Nullable は「項目がない」と「null」を区別する。
type Nullable[T any] struct {
	Set   bool
	Value *T
}

func Some[T any](v *T) Nullable[T] { return Nullable[T]{Set: true, Value: v} }

func (n *Nullable[T]) UnmarshalJSON(b []byte) error {
	n.Set, n.Value = true, nil
	if bytes.Equal(bytes.TrimSpace(b), []byte("null")) {
		return nil
	}
	n.Value = new(T)
	return json.Unmarshal(b, n.Value)
}

func (n Nullable[T]) MarshalJSON() ([]byte, error) { return json.Marshal(n.Value) }

type Goal struct {
	Type        string   `json:"type"`
	DistanceM   *float64 `json:"distance_m,omitempty"`
	DurationS   *int32   `json:"duration_s,omitempty"`
	TargetPaceS int32    `json:"target_pace_s"`
}

type Score struct {
	FormulaVersion  int32             `json:"formula_version"`
	PacePoints      *float64          `json:"pace_points"`
	StabilityPoints Nullable[float64] `json:"stability_points"`
	GoalPoints      *float64          `json:"goal_points"`
	Total           *int32            `json:"total"`
}

type Split struct {
	SplitNo   int32   `json:"split_no"`
	DistanceM float64 `json:"distance_m"`
	MovingMs  int32   `json:"moving_ms"`
	IsValid   *bool   `json:"is_valid"`
}

type GPSSegment struct {
	SegmentNo    int32     `json:"segment_no"`
	SourceDevice string    `json:"source_device"`
	IsFilled     *bool     `json:"is_filled"`
	ElapsedMs    []int32   `json:"elapsed_ms"`
	Lat          []float64 `json:"lat"`
	Lon          []float64 `json:"lon"`
	AltitudeM    []float64 `json:"altitude_m"`
	AccuracyM    []float32 `json:"accuracy_m"`
}

type Cadence struct {
	ElapsedMs []int32   `json:"elapsed_ms"`
	SPM       []float32 `json:"spm"`
}

type HeartRate struct {
	ElapsedMs []int32 `json:"elapsed_ms"`
	BPM       []int16 `json:"bpm"`
}

// Core は送信と取得の両方で使う項目。
type Core struct {
	Revision      int32           `json:"revision"`
	PrimaryDevice string          `json:"primary_device"`
	StartedAt     time.Time       `json:"started_at"`
	EndedAt       time.Time       `json:"ended_at"`
	TimeZone      string          `json:"time_zone"`
	DistanceM     *float64        `json:"distance_m"`
	MovingMs      *int32          `json:"moving_ms"`
	Goal          Goal            `json:"goal"`
	EndReason     string          `json:"end_reason"`
	Score         Nullable[Score] `json:"score"`
}

type Upload struct {
	Core
	Splits    []Split                `json:"splits"`
	GPS       Nullable[[]GPSSegment] `json:"gps"`
	Cadence   Nullable[Cadence]      `json:"cadence"`
	HeartRate Nullable[HeartRate]    `json:"heart_rate"`
}

// Series は取得用の時系列データ。ない項目は null になる。
type Series struct {
	GPS       []GPSSegment `json:"gps"`
	Cadence   *Cadence     `json:"cadence"`
	HeartRate *HeartRate   `json:"heart_rate"`
}

type Skipped struct {
	Field  string `json:"field"`
	Reason string `json:"reason"`
}

type UploadResult struct {
	RunID    uuid.UUID `json:"run_id"`
	Revision int32     `json:"revision"`
	Skipped  []Skipped `json:"skipped"`
	Created  bool      `json:"-"`
}

type Summary struct {
	ID        uuid.UUID `json:"id"`
	LocalDate string    `json:"local_date"`
	AvgPaceS  *float64  `json:"avg_pace_s"`
	Core
}

type Detail struct {
	Summary
	Splits       []Split    `json:"splits"`
	AvgBPM       *int16     `json:"avg_bpm"`
	MaxBPM       *int16     `json:"max_bpm"`
	GPSDeletedAt *time.Time `json:"gps_deleted_at"`
}
