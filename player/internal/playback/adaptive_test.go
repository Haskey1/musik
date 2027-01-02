package playback

import (
	"fmt"
	"math"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/config"
	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/queue"
)

func adaptiveCatalog(t testing.TB, size int) *index.Index {
	t.Helper()
	idx := index.New(config.Config{})
	rows := make([]db.TrackRow, size)
	for n := range rows {
		rows[n] = db.TrackRow{ID: int64(n + 1), Title: fmt.Sprintf("Track %d", n), Artist: fmt.Sprintf("Artist %d", n%1000),
			HasBPM: true, BPM: 60, Dim: 2, Embedding: index.Float32Bytes([]float32{1, 0})}
	}
	rows[5].BPM = 150
	rows[5].Embedding = index.Float32Bytes([]float32{0, 1})
	rows[6].ArtistSegments = []string{"Guest", rows[0].Artist}
	rows[7].Artist, rows[7].Title = rows[0].Artist, rows[0].Title
	if err := idx.Load(rows); err != nil {
		t.Fatal(err)
	}
	return idx
}

func TestAdaptiveMoodEvidenceAndDecay(t *testing.T) {
	idx := adaptiveCatalog(t, 12)
	now := time.Now()
	var data []db.RadioListen
	mood := func(at time.Time) sessionMood { return buildMood(idx, data, at, time.Time{}) }
	for n := 1; n <= 5; n++ {
		data = append(data, db.RadioListen{TrackID: int64(n), Outcome: "finished", At: now})
		if n < 3 && mood(now).strength != 0 {
			t.Fatal("premature mood")
		}
	}
	m := mood(now)
	if m.label() != "calm" || math.Abs(m.strength-.10) > .0001 || m.boost(idx.MetaAt(0), idx.Vector(0)) <= m.boost(idx.MetaAt(5), idx.Vector(5)) {
		t.Fatalf("passive: %+v", m)
	}
	if math.Abs(mood(now.Add(time.Hour)).strength-.05) > .0001 || mood(now.Add(2*time.Hour)).strength != 0 {
		t.Fatal("decay")
	}
	if buildMood(idx, data, now, now).strength != 0 {
		t.Fatal("reset")
	}
	for i := range data {
		data[i].Intent = "choice"
	}
	if math.Abs(mood(now).strength-.30) > .0001 {
		t.Fatal("manual selection")
	}
	for i := range data {
		data[i].TrackID = 1
	}
	if mood(now).strength != 0 {
		t.Fatal("repeat trained the mood")
	}
	if queue.MoodPresetScore(index.Meta{KeyName: "C", KeyMode: "minor"}, "sad") <= 0 {
		t.Fatal("separate key mode ignored")
	}
}

func TestAdaptiveSkipsAloneDoNotChooseMood(t *testing.T) {
	idx := adaptiveCatalog(t, 12)
	now := time.Now()
	var h []db.RadioListen
	for id := int64(1); id <= 5; id++ {
		h = append(h, db.RadioListen{TrackID: id, At: now, Outcome: "early_skip", Intent: "choice", Seconds: 4})
	}
	if m := buildMood(idx, h, now, time.Time{}); m.strength != 0 || m.label() != "" {
		t.Fatalf("steered on skips alone: %+v", m)
	}
}

func TestAdaptiveRestartProgressAndSeek(t *testing.T) {
	for _, resume := range []bool{false, true} {
		t.Run(fmt.Sprint(resume), func(t *testing.T) {
			e := testEngine(t)
			insertPlaybackTracks(t, e)
			s := e.StartFixed([]int64{11, 22}, "playlist", "Test", "user", 0, 0)
			send := func(kind string, heard float64, reason string) {
				t.Helper()
				dur, pos := 180., 180.
				res := e.ApplyEvent(s, Event{Type: kind, TrackID: s.Current, ImpressionID: s.CurrentItem.ImpressionID, EventID: db.NewID(), ListenedSec: &heard, DurationSec: &dur, PositionSec: &pos, Reason: reason})
				if !res.OK || res.Ignored {
					t.Fatalf("%s: %+v", kind, res)
				}
			}
			send("track_start", 0, "")
			send("progress", 150, "")
			s = hydrate(playSessionRow(s, s.CurrentItem))
			want := 150.
			if resume {
				send("progress", 10, "")
				send("progress", 170, "")
				want = 170
			}
			send("skip", 0, "")
			send("track_start", 0, "")
			send("progress", 5, "")
			send("track_end", 0, "completed")
			got, err := e.Store.RadioListens(time.Now(), true)
			if err != nil || len(got) != 2 || got[1].Seconds != want || got[1].Outcome != "finished" || got[0].Seconds != 5 || got[0].Outcome != "partial" {
				t.Fatalf("restart=%v signals=%+v err=%v", resume, got, err)
			}
		})
	}
}

func TestRadioIntentWeights(t *testing.T) {
	for _, tc := range []struct {
		intent, outcome      string
		liked                bool
		seconds, ratio, want float64
	}{
		{"choice", "finished", false, 150, 1, 1}, {"", "finished", false, 150, 1, .4}, {"boosted", "finished", false, 150, 1, .2},
		{"", "partial", false, 100, .66, .2}, {"choice", "partial", false, 70, .46, 0}, {"choice", "early_skip", false, 4, .02, -.7},
		{"", "early_skip", false, 25, .16, -.5}, {"", "finished", true, 150, 1, .55},
	} {
		if got := listenWeight(db.RadioListen{Intent: tc.intent, Outcome: tc.outcome, Liked: tc.liked, Seconds: tc.seconds, Ratio: tc.ratio}); math.Abs(got-tc.want) > 1e-6 {
			t.Errorf("%v got %f", tc, got)
		}
	}
}

func TestRotationCooldownAndRelaxation(t *testing.T) {
	now := time.Now()
	idx := adaptiveCatalog(t, 60)
	d := 24 * time.Hour
	for _, tc := range []struct {
		results []string
		days    int
		choice  bool
	}{
		{[]string{"early_skip"}, 9, false}, {[]string{"early_skip", "early_skip"}, 14, false},
		{[]string{"early_skip", "early_skip", "early_skip"}, 30, false},
		{[]string{"early_skip", "finished", "early_skip"}, 9, false},
		{[]string{"finished", "early_skip", "early_skip"}, 3, true},
		{[]string{"finished", "finished"}, 4, false}, {[]string{"partial"}, 7, false},
	} {
		var h []db.RadioListen
		for i, result := range tc.results {
			v := db.RadioListen{TrackID: 1, At: now.Add(-time.Duration(i) * time.Hour), Outcome: result}
			if tc.choice && i == 0 {
				v.Intent = "choice"
			}
			h = append(h, v)
		}
		until := now.Add(time.Duration(tc.days) * d)
		songs, artists := buildRotation(idx, h, until.Add(-time.Minute), 0)
		if !songs[1] || !songs[8] || !artists[7] {
			t.Fatalf("missed song, clone or collaborator: %+v", tc)
		}
		after, _ := buildRotation(idx, h, until, 0)
		if after[1] {
			t.Fatal(tc)
		}
	}
	p := radioPlan{rotate: true, songs: map[int64]bool{1: true}, artists: map[int64]bool{5: true}}
	base := map[int64]bool{4: true}
	masks := p.filters(base)
	if len(masks) != 3 || !masks[0][5] || masks[1][5] || !masks[1][1] || masks[2][1] || len(base) != 1 {
		t.Fatal(masks)
	}
	for _, mask := range masks {
		if !mask[4] {
			t.Fatal("base exclusion cleared")
		}
	}
}

func TestAdaptiveRotationTinyCatalogKeepsPlaying(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	s := e.Start("radio", nil, nil)
	s.Lock()
	defer s.Unlock()
	seen := map[int64]bool{}
	for i := 0; i < 3; i++ {
		if s.Current == 0 || seen[s.Current] {
			t.Fatalf("repeated before exhausting catalog: %d after %v", s.Current, seen)
		}
		seen[s.Current] = true
		for _, kind := range []string{"track_start", "skip"} {
			sec := 3.
			res := e.ApplyEvent(s, Event{Type: kind, TrackID: s.Current, ImpressionID: s.CurrentItem.ImpressionID, EventID: db.NewID(), ListenedSec: &sec})
			if !res.OK || res.Ignored || res.Ended {
				t.Fatalf("%v: %+v", kind, res)
			}
		}
	}
}

func TestAdaptiveClonesShareFeedback(t *testing.T) {
	idx := adaptiveCatalog(t, 12)
	now := time.Now()
	h := []db.RadioListen{
		{TrackID: 8, At: now, Outcome: "finished", Intent: "choice"},
		{TrackID: 1, At: now.Add(-time.Hour), Outcome: "early_skip"},
		{TrackID: 2, At: now.Add(-time.Hour), Outcome: "finished"},
	}
	if m := buildMood(idx, h, now, time.Time{}); m.strength > 0 {
		t.Fatal("two files supplied mood quorum")
	}
	songs, _ := buildRotation(idx, h, now.Add(4*24*time.Hour), 0)
	if songs[1] || songs[8] {
		t.Fatal("manual finish did not end skip streak for all copies")
	}
}

func TestAdaptiveSkipStreakLastsFullThirtyDays(t *testing.T) {
	idx := adaptiveCatalog(t, 12)
	now := time.Now()
	var h []db.RadioListen
	for _, days := range []int{29, 43, 52} {
		h = append(h, db.RadioListen{TrackID: 1, Outcome: "early_skip", At: now.Add(-time.Duration(days) * 24 * time.Hour)})
	}
	songs, artists := buildRotation(idx, h, now, 0)
	if !songs[1] || !songs[8] || len(artists) == 0 {
		t.Fatal(songs, artists)
	}
	songs, artists = buildRotation(idx, h, now.Add(24*time.Hour), 0)
	if len(songs) > 0 || len(artists) > 0 {
		t.Fatal("old rotation signals did not expire")
	}
}

func TestArtistRestDistinctSkips(t *testing.T) {
	now := time.Now()
	var a artistHistory
	for _, id := range []int64{1, 1, 2} {
		a.observe(db.RadioListen{TrackID: id, Outcome: "early_skip", At: now}, 31)
	}
	if !a.resting(now.Add(time.Hour)) || a.resting(now.Add(2*time.Hour)) {
		t.Fatal("two distinct songs")
	}
	a.observe(db.RadioListen{TrackID: 3, Outcome: "early_skip", At: now}, 32)
	if !a.resting(now.Add(5*time.Hour)) || a.resting(now.Add(6*time.Hour)) {
		t.Fatal("three songs")
	}
	for _, p := range []int{0, 6, 7} {
		var v artistHistory
		v.observe(db.RadioListen{}, p)
		if v.resting(now) != (p < 7) {
			t.Fatal(p)
		}
	}
	var v artistHistory
	for _, p := range []int{8, 15, 29} {
		v.observe(db.RadioListen{}, p)
	}
	if !v.resting(now) {
		t.Fatal("3 in 30")
	}
}

func BenchmarkAdaptiveRotation(b *testing.B) {
	for _, size := range []int{2000, 50000} {
		b.Run(fmt.Sprint(size), func(b *testing.B) {
			idx := adaptiveCatalog(b, size)
			now := time.Now()
			h := make([]db.RadioListen, 2000)
			for i := range h {
				h[i] = db.RadioListen{TrackID: int64(i + 1), Outcome: "finished", At: now.Add(-time.Duration(i) * 20 * time.Minute)}
			}
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				buildRotation(idx, h, now, 0)
				buildMood(idx, h, now, time.Time{})
			}
		})
	}
}
