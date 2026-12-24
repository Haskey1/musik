package playback

import (
	"fmt"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
)

func TestRepeatRollsBackOnImpressionInsertFailure(t *testing.T) {
	e := testEngine(t)
	if e.Store.Dialect != db.SQLite {
		t.Skip("SQLite fault injection")
	}
	insertPlaybackTracks(t, e)
	s := e.StartFixed([]int64{11, 22}, "listen", "", "", 0, 0)
	old := s.CurrentItem.ImpressionID
	if r := e.ApplyEvent(s, Event{Type: "track_start", TrackID: 11, ImpressionID: old}); !r.OK {
		t.Fatal(r)
	}
	if _, err := e.Store.DB.Exec(`CREATE TRIGGER reject_repeat BEFORE INSERT ON recommendation_impressions
        BEGIN SELECT RAISE(ABORT, 'test insert failure'); END`); err != nil {
		t.Fatal(err)
	}
	seconds := 180.0
	ev := Event{Type: "track_end", TrackID: 11, ImpressionID: old, EventID: "repeat", Reason: "repeat", DurationSec: &seconds, ListenedSec: &seconds}
	if r := e.ApplyEvent(s, ev); r.Error == "" || s.CurrentItem.ImpressionID != old {
		t.Fatalf("failed repeat: %+v", r)
	}
	if _, err := e.Store.DB.Exec("DROP TRIGGER reject_repeat"); err != nil {
		t.Fatal(err)
	}
	var outcome string
	if err := e.Store.DB.QueryRow("SELECT outcome FROM recommendation_impressions WHERE impression_id=?", old).Scan(&outcome); err != nil || outcome != "pending" {
		t.Errorf("failed repeat closed original: %q, %v", outcome, err)
	}
	r := e.ApplyEvent(s, ev)
	if !r.OK || r.Ignored || s.CurrentItem.ImpressionID == old || s.DailyPos != 0 {
		t.Fatalf("retry: %+v", r)
	}
	fresh := New(e.Cfg, e.Store, e.Idx, e.Taste, e.Builder)
	restored := fresh.Get(s.ID)
	if restored == nil || restored.CurrentItem.ImpressionID != s.CurrentItem.ImpressionID {
		t.Fatalf("repeat was not persisted before ACK")
	}
	if r := fresh.ApplyEvent(restored, ev); !r.Ignored || r.NextID != 11 || restored.CurrentItem.ImpressionID != s.CurrentItem.ImpressionID {
		t.Fatalf("lost response retry after restart: %+v", r)
	}
	var impressions, finishes, terminal int
	if err := e.Store.DB.QueryRow("SELECT COUNT(*) FROM recommendation_impressions WHERE session_id=?", s.ID).Scan(&impressions); err != nil || impressions != 2 {
		t.Fatalf("impressions=%d, %v", impressions, err)
	}
	if err := e.Store.DB.QueryRow("SELECT finishes FROM track_stats WHERE track_id=11").Scan(&finishes); err != nil || finishes != 1 {
		t.Fatalf("finishes=%d, %v", finishes, err)
	}
	if err := e.Store.DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE impression_id=? AND action='track_end'", old).Scan(&terminal); err != nil || terminal != 1 {
		t.Fatalf("terminal history=%d, %v", terminal, err)
	}
	ev = Event{Type: "track_start", TrackID: 11, ImpressionID: restored.CurrentItem.ImpressionID}
	if r := fresh.ApplyEvent(restored, ev); !r.OK {
		t.Fatal(r)
	}
	ev.Type = "skip"
	if r := fresh.ApplyEvent(restored, ev); !r.OK || r.NextID != 22 || restored.DailyPos != 1 {
		t.Fatalf("Next: %+v", r)
	}
}

func TestMissingStartClosesOccurrenceWithoutTraining(t *testing.T) {
	for _, action := range []string{"repeat", "skip"} {
		t.Run(action, func(t *testing.T) {
			e := testEngine(t)
			insertPlaybackTracks(t, e)
			s := e.StartFixed([]int64{11, 22}, "listen", "", "", 0, 0)
			seconds := 180.0
			ev := Event{Type: "track_end", Reason: action, TrackID: 11, ImpressionID: s.CurrentItem.ImpressionID,
				EventID: "end", DurationSec: &seconds, ListenedSec: &seconds}
			want := int64(11)
			if action == "skip" {
				ev.Type, want = "skip", 22
			}
			if r := e.ApplyEvent(s, ev); !r.OK || r.SignedWeight != 0 || r.NextID != want {
				t.Fatalf("terminal event: %+v", r)
			}
			var outcome string
			if err := e.Store.DB.QueryRow("SELECT outcome FROM recommendation_impressions WHERE impression_id=?", ev.ImpressionID).Scan(&outcome); err != nil || outcome != "abandoned" {
				t.Fatalf("old outcome=%q, %v", outcome, err)
			}
			var pending, signals int
			if err := e.Store.DB.QueryRow("SELECT COUNT(*) FROM recommendation_impressions WHERE session_id=? AND outcome='pending'", s.ID).Scan(&pending); err != nil || pending != 1 {
				t.Fatalf("pending=%d, %v", pending, err)
			}
			if err := e.Store.DB.QueryRow("SELECT COALESCE(SUM(plays+finishes+partial+early_skips),0) FROM track_stats").Scan(&signals); err != nil || signals != 0 {
				t.Fatalf("signals=%d, %v", signals, err)
			}
			stats, err := e.Store.ListeningPeriodStats(time.Now().Add(-time.Hour), time.Now().Add(time.Hour))
			if err != nil || stats.FinishRate != 0 || stats.ListenedSeconds != seconds {
				t.Fatalf("stats=%+v, %v", stats, err)
			}
		})
	}
}

func TestQueuedStartAndRadioBackUseCurrentOccurrence(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	seed := int64(11)
	s := e.Start("radio", &seed, nil)
	first := s.CurrentItem
	if r := e.ApplyEvent(s, Event{Type: "track_start", TrackID: first.TrackID, ImpressionID: first.ImpressionID}); !r.OK || r.Ignored {
		t.Fatal(r)
	}
	queued := s.Queue[0]
	ev := Event{Type: "track_start", TrackID: queued.TrackID, ImpressionID: queued.ImpressionID, EventID: "queued"}
	if r := e.ApplyEvent(s, ev); !r.OK || r.Ignored || s.CurrentItem.ImpressionID != queued.ImpressionID || s.Current != queued.TrackID {
		t.Fatalf("queued start: %+v", r)
	}
	if err := e.Back(s); err != nil || s.Current != first.TrackID || s.Queue[0].TrackID != queued.TrackID || s.Queue[0].ImpressionID == queued.ImpressionID {
		t.Fatalf("radio Back did not renew the played queue item: %v", err)
	}
	ev.EventID = "late-queued"
	if r := e.ApplyEvent(s, ev); !r.Ignored || s.CurrentItem.Source != "back" {
		t.Fatalf("late start after radio Back: %+v", r)
	}
	ev.ImpressionID, ev.EventID = s.Queue[0].ImpressionID, "new-queued"
	if r := e.ApplyEvent(s, ev); !r.OK || r.Ignored || s.CurrentItem.ImpressionID != ev.ImpressionID {
		t.Fatalf("requeued start: %+v", r)
	}
}

func TestRepeatDoesNotLearnIncomingTransitionAgain(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	s := e.StartFixed([]int64{11, 22, 33}, "listen", "", "", 0, 0)
	for i, id := range []int64{11, 22, 22, 22, 22, 22, 33} {
		ev := Event{Type: "track_start", EventID: fmt.Sprintf("start-%d", i), TrackID: id, ImpressionID: s.CurrentItem.ImpressionID}
		if r := e.ApplyEvent(s, ev); !r.OK || r.Ignored {
			t.Fatal(r)
		}
		if r := e.ApplyEvent(s, ev); !r.OK || !r.Ignored {
			t.Fatal(r)
		}
		seconds := 180.0
		ev.Type, ev.EventID, ev.Reason = "track_end", fmt.Sprintf("end-%d", i), "completed"
		ev.DurationSec, ev.ListenedSec = &seconds, &seconds
		if id == 22 && i < 5 {
			ev.Reason = "repeat"
		}
		if r := e.ApplyEvent(s, ev); !r.OK || r.Ignored {
			t.Fatal(r)
		}
		if r := e.ApplyEvent(s, ev); !r.OK || !r.Ignored {
			t.Fatal(r)
		}
	}
	var plays, finishes int
	if err := e.Store.DB.QueryRow("SELECT plays,finishes FROM track_stats WHERE track_id=22").Scan(&plays, &finishes); err != nil || plays != 5 || finishes != 5 {
		t.Fatalf("B plays=%d finishes=%d %v", plays, finishes, err)
	}
	for _, edge := range [][2]int64{{11, 22}, {22, 33}} {
		var weight float64
		if err := e.Store.DB.QueryRow("SELECT weight FROM transitions WHERE from_id=? AND to_id=?", edge[0], edge[1]).Scan(&weight); err != nil || weight != 1 || e.transitions[edge[0]][edge[1]] != 1 {
			t.Errorf("edge %v DB=%f memory=%f err=%v", edge, weight, e.transitions[edge[0]][edge[1]], err)
		}
		var finished int
		if err := e.Store.DB.QueryRow("SELECT finished_count FROM transition_stats WHERE from_id=? AND to_id=?", edge[0], edge[1]).Scan(&finished); err != nil || finished != 1 {
			t.Errorf("edge %v outcome count=%d, %v", edge, finished, err)
		}
	}
}

func TestPlaybackErrorDoesNotFinishListeningPeriod(t *testing.T) {
	for _, tc := range []struct {
		seconds, duration, progress float64
		legacy                      bool
	}{
		{0, 180, 0, false}, {2, 180, 0, false}, {150, 180, 0, false}, {170, 180, 150, false},
		{180, 180, 0, false}, {12, 12, 12, false}, {170, 180, 150, true},
	} {
		t.Run(fmt.Sprintf("%+v", tc), func(t *testing.T) {
			e := testEngine(t)
			insertPlaybackTracks(t, e)
			s := e.StartFixed([]int64{11, 22}, "listen", "", "", 0, 0)
			ev := Event{Type: "track_start", TrackID: 11, ImpressionID: s.CurrentItem.ImpressionID}
			if tc.legacy {
				ev.ImpressionID = ""
			}
			started := tc.seconds > 0
			if started {
				e.ApplyEvent(s, ev)
			}
			if tc.progress > 0 {
				ev.Type, ev.ListenedSec, ev.DurationSec = "progress", &tc.progress, &tc.duration
				e.ApplyEvent(s, ev)
			}
			ev.Type, ev.ListenedSec, ev.DurationSec = "playback_error", &tc.seconds, &tc.duration
			if r := e.ApplyEvent(s, ev); !r.OK || r.SignedWeight != 0 || r.NextID != 22 {
				t.Fatal(r)
			}
			stats, err := e.Store.ListeningPeriodStats(time.Now().Add(-time.Hour), time.Now().Add(time.Hour))
			if err != nil || stats.FinishRate != 0 || stats.ListenedSeconds != tc.seconds {
				t.Fatalf("stats=%+v, %v", stats, err)
			}
			var historySeconds float64
			var outcome string
			if err := e.Store.DB.QueryRow(`SELECT h.listened_sec, i.outcome FROM listening_history h
                JOIN recommendation_impressions i ON i.impression_id=h.impression_id
                WHERE h.session_id=? AND h.action='playback_error'`, s.ID).Scan(&historySeconds, &outcome); err != nil || outcome != "abandoned" || historySeconds != tc.seconds {
				t.Fatalf("history seconds=%v, outcome=%q, err=%v", historySeconds, outcome, err)
			}
			var signals int
			if err := e.Store.DB.QueryRow("SELECT COALESCE(SUM(finishes+partial+early_skips),0) FROM track_stats").Scan(&signals); err != nil || signals != 0 {
				t.Fatalf("signals=%d, %v", signals, err)
			}
		})
	}
}
