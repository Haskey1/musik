package playback

import (
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/config"
	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/queue"
	"github.com/torwin-job/musik/player/internal/taste"
	"github.com/torwin-job/musik/player/internal/testdb"
)

func testEngine(t *testing.T) *Engine {
	t.Helper()
	path := filepath.Join(t.TempDir(), "playback-test.db")
	databaseURL, path := testdb.Target(t, path)
	store, err := db.OpenDatabase(databaseURL, path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = store.Close() })

	cfg := config.Config{QueueSize: 6, ProfileFormingAt: 3, ProfileReadyAt: 8, ExploreRatio: 0.15}
	idx := index.New(cfg)
	rows := []db.TrackRow{
		{ID: 11, Title: "One", Artist: "Artist", Album: "Album", Embedding: index.Float32Bytes([]float32{1, 11}), Dim: 2},
		{ID: 22, Title: "Two", Artist: "Artist", Album: "Album", Embedding: index.Float32Bytes([]float32{1, 22}), Dim: 2},
		{ID: 33, Title: "Three", Artist: "Artist", Album: "Album", Embedding: index.Float32Bytes([]float32{1, 33}), Dim: 2},
	}
	if err := idx.Load(rows); err != nil {
		t.Fatal(err)
	}
	return New(cfg, store, idx, taste.New(), queue.NewBuilder(idx, cfg))
}

func TestStartFixedPreservesOrderAndStartPosition(t *testing.T) {
	tests := []struct {
		name         string
		startIndex   int
		startTrackID int64
		wantIndex    int
		wantCurrent  int64
	}{
		{name: "index", startIndex: 2, wantIndex: 2, wantCurrent: 33},
		{name: "track id overrides index", startIndex: 0, startTrackID: 22, wantIndex: 1, wantCurrent: 22},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			engine := testEngine(t)
			order := []int64{11, 22, 33}
			session := engine.StartFixed(
				append([]int64(nil), order...), "playlist", "Ordered", "daily",
				test.startIndex, test.startTrackID,
			)
			if !reflect.DeepEqual(session.DailyIDs, order) {
				t.Fatalf("session order = %v, want %v", session.DailyIDs, order)
			}
			if session.DailyPos != test.wantIndex || session.Current != test.wantCurrent {
				t.Fatalf("position/current = %d/%d, want %d/%d",
					session.DailyPos, session.Current, test.wantIndex, test.wantCurrent)
			}

			row, ok, err := engine.Store.LoadPlaySession(session.ID)
			if err != nil {
				t.Fatal(err)
			}
			if !ok {
				t.Fatal("fixed session was not persisted")
			}
			var persistedOrder []int64
			if err := json.Unmarshal([]byte(row.DailyIDsJSON), &persistedOrder); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(persistedOrder, order) {
				t.Fatalf("persisted order = %v, want %v", persistedOrder, order)
			}
			if row.DailyPos != test.wantIndex || row.CurrentID != test.wantCurrent {
				t.Fatalf("persisted position/current = %d/%d, want %d/%d",
					row.DailyPos, row.CurrentID, test.wantIndex, test.wantCurrent)
			}
		})
	}
}

func TestFixedJumpDuplicateOccurrences(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	for _, ids := range [][]int64{{11, 22, 11, 33}, {11, 11, 33}} {
		s := e.StartFixed(ids, "listen", "", "", 0, 0)
		second := len(ids) - 2
		first := s.CurrentItem.ImpressionID
		if err := e.Jump(s, &second, 0); err != nil || s.DailyPos != second || s.Current != 11 || first == s.CurrentItem.ImpressionID {
			t.Fatalf("jump to second A at %d: %v", s.DailyPos, err)
		}
		if e.Advance(s) != 33 {
			t.Fatal("expected C")
		}
		if err := e.Back(s); err != nil || s.DailyPos != second {
			t.Fatal("back lost duplicate")
		}
		zero := 0
		if err := e.Jump(s, &zero, 0); err != nil || s.DailyPos != 0 {
			t.Fatal("jump to first A")
		}
	}
}

func TestRepeatKeepsOccurrenceAndCountsEachPlay(t *testing.T) {
	for _, radio := range []bool{false, true} {
		e := testEngine(t)
		insertPlaybackTracks(t, e)
		s := e.StartFixed([]int64{11, 22, 11, 33}, "listen", "", "", 2, 0)
		if radio {
			s = e.Start("radio", nil, nil)
		}
		s.Lock()
		id, pos := s.Current, s.DailyPos
		duration := 180.0
		for i := 0; i < 5; i++ {
			imp := s.CurrentItem.ImpressionID
			ev := Event{TrackID: id, Type: "track_start", ImpressionID: imp}
			if res := e.ApplyEvent(s, ev); !res.OK || imp == "" {
				t.Fatalf("start %d: %+v", i, res)
			}
			ev.Type, ev.EventID, ev.Reason, ev.DurationSec, ev.ListenedSec = "track_end", fmt.Sprintf("end-%d", i), "repeat", &duration, &duration
			if i == 4 {
				ev.Reason = "completed"
			}
			res := e.ApplyEvent(s, ev)
			if !res.OK || res.Ignored {
				t.Fatalf("end %d: %+v", i, res)
			}
			if i < 4 && (s.Current != id || s.DailyPos != pos || s.CurrentItem.ImpressionID == imp) {
				t.Fatalf("repeat moved or reused impression %d", i)
			}
			if retry := e.ApplyEvent(s, ev); !retry.Ignored || retry.NextID != res.NextID {
				t.Fatalf("retry: %+v", retry)
			}
		}
		if !radio && s.Current != 33 {
			t.Fatal("expected C after disabling repeat")
		}
		s.Unlock()
		var plays, finishes int
		if err := e.Store.DB.QueryRow("SELECT plays,finishes FROM track_stats WHERE track_id=?", id).Scan(&plays, &finishes); err != nil || plays != 5 || finishes != 5 {
			t.Fatalf("plays=%d finishes=%d err=%v", plays, finishes, err)
		}
	}
}

func TestSeekThenRepeatAndManualNext(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	s := e.StartFixed([]int64{11, 22}, "listen", "", "", 0, 0)
	duration, listened := 180.0, 2.0
	for _, action := range []string{"track_end", "skip"} {
		ev := Event{TrackID: 11, ImpressionID: s.CurrentItem.ImpressionID, Type: "track_start"}
		if res := e.ApplyEvent(s, ev); !res.OK {
			t.Fatal(res.Error)
		}
		ev.Type, ev.DurationSec, ev.PositionSec, ev.ListenedSec = action, &duration, &duration, &listened
		if action == "track_end" {
			ev.Reason = "repeat"
		} else {
			ev.Reason = "skipped"
		}
		if res := e.ApplyEvent(s, ev); !res.OK || res.Ignored || res.SignedWeight != 0 {
			t.Fatalf("%s: %+v", action, res)
		}
	}
	var finishes, partial, skips int
	if err := e.Store.DB.QueryRow("SELECT finishes,partial,early_skips FROM track_stats WHERE track_id=11").Scan(&finishes, &partial, &skips); err != nil || finishes != 0 || partial != 1 || skips != 1 || s.Current != 22 {
		t.Fatalf("finish=%d partial=%d skip=%d next=%d err=%v", finishes, partial, skips, s.Current, err)
	}
}

func TestRadioPlaybackErrorDoesNotTrain(t *testing.T) {
	e := testEngine(t)
	insertPlaybackTracks(t, e)
	s := e.Start("radio", nil, nil)
	s.Lock()
	defer s.Unlock()
	ev := Event{Type: "track_start", TrackID: s.Current, ImpressionID: s.CurrentItem.ImpressionID}
	if res := e.ApplyEvent(s, ev); !res.OK {
		t.Fatal(res.Error)
	}
	before := s.TasteState
	ev.Type = "playback_error"
	res := e.ApplyEvent(s, ev)
	if !res.OK || res.Ignored || res.SignedWeight != 0 || res.NextID == ev.TrackID || res.NextID == 0 || !reflect.DeepEqual(before, s.TasteState) {
		t.Fatalf("radio failure: %+v", res)
	}
	if retry := e.ApplyEvent(s, ev); !retry.Ignored || retry.NextID != res.NextID {
		t.Fatal("radio advanced twice")
	}
}

func TestPlaybackErrorNeutralAndAdvancesOnce(t *testing.T) {
	for _, seconds := range []float64{0, 2, 170} {
		e := testEngine(t)
		insertPlaybackTracks(t, e)
		s := e.StartFixed([]int64{11, 11, 33}, "listen", "", "", 0, 0)
		duration := 180.0
		ev := Event{TrackID: 11, ImpressionID: s.CurrentItem.ImpressionID, Type: "track_start"}
		if seconds > 0 {
			e.ApplyEvent(s, ev)
		}
		ev.Type, ev.EventID, ev.DurationSec, ev.ListenedSec = "playback_error", "failed", &duration, &seconds
		if res := e.ApplyEvent(s, ev); !res.OK || res.SignedWeight != 0 || s.DailyPos != 1 {
			t.Fatalf("failure: %+v", res)
		}
		for _, key := range []string{"failed", "second-callback"} {
			ev.EventID = key
			if res := e.ApplyEvent(s, ev); !res.Ignored || s.DailyPos != 1 {
				t.Fatal("advanced twice")
			}
		}
		var outcome string
		if err := e.Store.DB.QueryRow("SELECT outcome FROM recommendation_impressions WHERE impression_id=?", ev.ImpressionID).Scan(&outcome); err != nil || outcome != "abandoned" {
			t.Fatalf("outcome=%s err=%v", outcome, err)
		}
		var signals int
		if err := e.Store.DB.QueryRow("SELECT COALESCE(SUM(finishes+early_skips+partial),0) FROM track_stats").Scan(&signals); err != nil || signals != 0 {
			t.Fatalf("signals=%d err=%v", signals, err)
		}
	}
}

func TestJumpPrefersTrackIDAndRadioQueue(t *testing.T) {
	engine := testEngine(t)
	session := engine.StartFixed([]int64{11, 22, 33}, "playlist", "Ordered", "daily", 0, 0)
	wrong := 0
	if err := engine.Jump(session, &wrong, 33); err != nil {
		t.Fatal(err)
	}
	if session.Current != 33 || session.DailyPos != 2 {
		t.Fatalf("playlist jump current/pos=%d/%d", session.Current, session.DailyPos)
	}

	radio := engine.Start("radio", nil, nil)
	radio.Lock()
	radio.Current = 11
	radio.Queue = []queue.Item{
		{TrackID: 22, Title: "Two"},
		{TrackID: 33, Title: "Three"},
	}
	if err := engine.Jump(radio, nil, 33); err != nil {
		t.Fatal(err)
	}
	if radio.Current != 33 {
		t.Fatalf("radio jump current=%d", radio.Current)
	}
	for _, item := range radio.Queue {
		if item.TrackID == 33 {
			t.Fatal("jumped radio track stayed in queue")
		}
	}
	radio.Unlock()
}

func TestBackRestoresRadioTrackAndFixedPosition(t *testing.T) {
	engine := testEngine(t)
	insertPlaybackTracks(t, engine)
	radio := engine.NewSession("radio")
	radio.Lock()
	radio.Current = 11
	radio.CurrentItem = queue.Item{TrackID: 11, Title: "One"}
	radio.Queue = []queue.Item{
		{TrackID: 22, Title: "Two"},
		{TrackID: 33, Title: "Three"},
		{TrackID: 11, Title: "pad"},
		{TrackID: 22, Title: "pad2"},
	}
	if next := engine.Advance(radio); next != 22 {
		t.Fatalf("advance=%d", next)
	}
	if err := engine.Back(radio); err != nil {
		t.Fatal(err)
	}
	if radio.Current != 11 {
		t.Fatalf("current=%d", radio.Current)
	}
	if len(radio.Queue) == 0 || radio.Queue[0].TrackID != 22 {
		t.Fatalf("queue=%+v", radio.Queue)
	}
	if err := engine.Back(radio); err == nil {
		t.Fatal("second back should fail")
	}
	radio.Unlock()

	fixed := engine.StartFixed([]int64{11, 22, 33}, "playlist", "Ordered", "daily", 0, 0)
	fixed.Lock()
	defer fixed.Unlock()
	if next := engine.Advance(fixed); next != 22 {
		t.Fatalf("fixed advance=%d", next)
	}
	if err := engine.Back(fixed); err != nil {
		t.Fatal(err)
	}
	if fixed.Current != 11 || fixed.DailyPos != 0 {
		t.Fatalf("fixed current/pos=%d/%d", fixed.Current, fixed.DailyPos)
	}
}

func TestResolvePlayIDsSentinels(t *testing.T) {
	engine := testEngine(t)
	_, _, err := engine.ResolvePlayIDs(PlaySpec{TrackIDs: []int64{999}})
	if !errors.Is(err, ErrNoTracks) {
		t.Fatalf("empty ids: %v", err)
	}
	_, _, err = engine.ResolvePlayIDs(PlaySpec{Artist: "Nobody"})
	if !errors.Is(err, ErrNothingFound) {
		t.Fatalf("artist: %v", err)
	}
	_, _, err = engine.ResolvePlayIDs(PlaySpec{TrackID: 999})
	if !errors.Is(err, ErrTrackNotFound) {
		t.Fatalf("track: %v", err)
	}
	_, _, err = engine.ResolvePlayIDs(PlaySpec{})
	if !errors.Is(err, ErrPlaySpec) {
		t.Fatalf("spec: %v", err)
	}
	sess := engine.StartFixed([]int64{11, 22}, "playlist", "List", "user", 0, 0)
	sess.Lock()
	defer sess.Unlock()
	missing := 5
	if err := engine.Jump(sess, &missing, 0); !errors.Is(err, ErrTrackNotInPlaylist) {
		t.Fatalf("jump: %v", err)
	}
	if err := engine.Back(sess); !errors.Is(err, ErrNoPrevious) {
		t.Fatalf("back: %v", err)
	}
}

func TestResolvePlayIDsByArtist(t *testing.T) {
	engine := testEngine(t)
	ids, name, err := engine.ResolvePlayIDs(PlaySpec{Artist: "Artist"})
	if err != nil {
		t.Fatal(err)
	}
	if name != "Artist" || !reflect.DeepEqual(ids, []int64{11, 22, 33}) {
		t.Fatalf("ids=%v name=%q", ids, name)
	}
}

func TestStartShareInitializesSession(t *testing.T) {
	engine := testEngine(t)

	session := engine.StartShare()
	current := engine.ShareCurrentTrackID(session)

	if session.Mode != "share" {
		t.Fatalf("mode = %q, want share", session.Mode)
	}
	if current == 0 {
		t.Fatal("current track was not selected")
	}
	if !session.Exclude[current] {
		t.Fatalf("current track %d was not excluded", current)
	}
	if len(session.Queue) == 0 {
		t.Fatal("share queue was not initialized")
	}
}

func TestPickStartRelaxesFullExclude(t *testing.T) {
	engine := testEngine(t)
	session := engine.NewSession("radio")
	session.Lock()
	defer session.Unlock()
	for _, id := range []int64{11, 22, 33} {
		session.Exclude[id] = true
	}

	got := engine.PickStart(session, nil)

	if got != 11 && got != 22 && got != 33 {
		t.Fatalf("PickStart=%d, want a catalog track", got)
	}
	if session.Exclude[got] {
		t.Fatalf("PickStart returned excluded track %d", got)
	}
}

func TestAdvanceRelaxesFullExclude(t *testing.T) {
	engine := testEngine(t)
	session := engine.NewSession("radio")
	session.Lock()
	defer session.Unlock()
	session.Current = 11
	session.Queue = nil
	for _, id := range []int64{11, 22, 33} {
		session.Exclude[id] = true
	}

	next := engine.Advance(session)

	if next != 11 && next != 22 && next != 33 {
		t.Fatalf("Advance=%d, want a catalog track", next)
	}
	for _, id := range []int64{11, 22, 33} {
		if id != next && session.Exclude[id] {
			t.Fatalf("track %d stayed excluded after relax", id)
		}
	}
}

func TestStartShareIsNotAnOwnerSession(t *testing.T) {
	engine := testEngine(t)
	owner := engine.NewSession("radio")
	share := engine.StartShare()

	if engine.SessionCount() != 1 {
		t.Fatalf("session count=%d, want 1 owner", engine.SessionCount())
	}
	if engine.Get(share.ID) != nil {
		t.Fatal("share session was registered")
	}
	if _, ok, err := engine.Store.LoadPlaySession(share.ID); err != nil || ok {
		t.Fatalf("share persisted ok=%v err=%v", ok, err)
	}
	if engine.Get(owner.ID) == nil {
		t.Fatal("owner session missing")
	}
}

func TestShareRowsDoNotEvictOwnerSessions(t *testing.T) {
	engine := testEngine(t)
	owner := engine.NewSession("radio")
	ownerUpdated := time.Now().Add(-48 * time.Hour).UTC().Format(time.RFC3339Nano)
	if err := engine.Store.UpsertPlaySession(db.PlaySessionRow{
		ID: owner.ID, Mode: "radio", UpdatedAt: ownerUpdated,
	}); err != nil {
		t.Fatal(err)
	}
	shareUpdated := time.Now().UTC().Format(time.RFC3339Nano)
	for i := 0; i < 70; i++ {
		if err := engine.Store.UpsertPlaySession(db.PlaySessionRow{
			ID: fmt.Sprintf("share-%d", i), Mode: "share", UpdatedAt: shareUpdated,
		}); err != nil {
			t.Fatal(err)
		}
	}

	_ = engine.NewSession("radio")

	if engine.Get(owner.ID) == nil {
		t.Fatal("share rows evicted the owner session")
	}
	n, err := engine.Store.CountPlaySessions()
	if err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Fatalf("owner sessions=%d, want 2", n)
	}
}

func TestAdvanceShareRestartsAfterAdvanceEnds(t *testing.T) {
	engine := testEngine(t)
	session := engine.NewSession("listen")
	session.Lock()
	session.Current = 11
	session.DailyIDs = []int64{11}
	session.DailyPos = 0
	session.Unlock()

	next := engine.AdvanceShare(session)

	if next == 0 {
		t.Fatal("share fallback did not select a track")
	}
	if session.Mode != "share" {
		t.Fatalf("mode = %q, want share", session.Mode)
	}
	if session.Current != next {
		t.Fatalf("current = %d, want %d", session.Current, next)
	}
	if !session.Exclude[next] {
		t.Fatalf("fallback track %d was not excluded", next)
	}
}

func TestSessionPersistsImpressionAndTasteState(t *testing.T) {
	engine := testEngine(t)
	session := engine.NewSession("radio")
	session.Lock()
	session.Current = 11
	session.CurrentItem = queue.Item{
		TrackID: 11, ImpressionID: "imp", RequestID: "req", Source: "exploit",
	}
	session.TasteState.Positive = taste.VectorState{
		Vector: []float32{1, 0}, Samples: 2,
	}
	session.TasteState.Negative = []taste.NegativePrototype{{
		Vector: []float32{0, 1}, Mass: 1, Samples: 1,
	}}
	engine.persistLocked(session)
	session.Unlock()

	row, ok, err := engine.Store.LoadPlaySession(session.ID)
	if err != nil || !ok {
		t.Fatalf("load row ok=%v err=%v", ok, err)
	}
	restored := hydrate(row)
	if restored.CurrentItem.ImpressionID != "imp" ||
		restored.CurrentItem.RequestID != "req" {
		t.Fatalf("restored current item=%+v", restored.CurrentItem)
	}
	if restored.TasteState.Positive.Samples != 2 ||
		len(restored.TasteState.Negative) != 1 {
		t.Fatalf("restored taste=%+v", restored.TasteState)
	}
}

func insertPlaybackTracks(t *testing.T, engine *Engine) {
	t.Helper()
	for _, id := range []int64{11, 22, 33} {
		if _, err := engine.Store.DB.Exec(
			`INSERT INTO tracks(id, path, title, artist, duration, created_at, updated_at) VALUES (?,?,?,?,?, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')`,
			id, fmt.Sprintf("/t-%d.flac", id), "T", "Artist", 180,
		); err != nil {
			t.Fatal(err)
		}
	}
}

func TestRadioStartAssignsImpressionAndIdempotentLifecycle(t *testing.T) {
	engine := testEngine(t)
	insertPlaybackTracks(t, engine)
	session := engine.Start("radio", nil, nil)
	session.Lock()
	defer session.Unlock()
	if session.CurrentItem.ImpressionID == "" || session.CurrentItem.Source == "" {
		t.Fatalf("start track missing impression: %+v", session.CurrentItem)
	}
	if session.CurrentItem.Source != "radio_start" {
		t.Fatalf("source=%q, want radio_start", session.CurrentItem.Source)
	}
	for _, item := range session.Queue {
		if item.ImpressionID == "" || item.RequestID == "" {
			t.Fatalf("queue item missing identity: %+v", item)
		}
	}

	start := Event{
		Type: "track_start", EventID: "start-1", TrackID: session.Current,
		ImpressionID: session.CurrentItem.ImpressionID,
	}
	if result := engine.ApplyEvent(session, start); !result.OK || result.Ignored {
		t.Fatalf("start=%+v", result)
	}
	retry := engine.ApplyEvent(session, start)
	if !retry.OK || !retry.Ignored {
		t.Fatalf("retry start should be ignored: %+v", retry)
	}
	var plays, shown int
	if err := engine.Store.DB.QueryRow(
		`SELECT plays FROM track_stats WHERE track_id=?`, session.Current,
	).Scan(&plays); err != nil || plays != 1 {
		t.Fatalf("plays=%d err=%v", plays, err)
	}
	if err := engine.Store.DB.QueryRow(
		`SELECT shown FROM rec_stats WHERE track_id=?`, session.Current,
	).Scan(&shown); err != nil || shown != 1 {
		t.Fatalf("shown=%d err=%v", shown, err)
	}

	extraID, extraReq := db.NewID(), db.NewID()
	if err := engine.Store.CreateRecommendationRequest(db.RecommendationRequest{
		RequestID: extraReq, SessionID: session.ID, Reason: "stale",
		PolicyVersion: "test", CandidateCount: 1,
	}, []db.RecommendationImpression{{
		ImpressionID: extraID, SessionID: session.ID, TrackID: 33, Source: "exploit",
	}}, nil); err != nil {
		t.Fatal(err)
	}
	session.Exclude[33] = true
	session.Queue = append(session.Queue, queue.Item{
		TrackID: 33, ImpressionID: extraID, RequestID: extraReq, Source: "exploit",
	})
	engine.RefreshQueue(session, session.Current, "like")
	var superseded string
	if err := engine.Store.DB.QueryRow(
		`SELECT outcome FROM recommendation_impressions WHERE impression_id=?`, extraID,
	).Scan(&superseded); err != nil {
		t.Fatal(err)
	}
	if superseded != "superseded" {
		t.Fatalf("displaced impression outcome=%q, want superseded", superseded)
	}

	dur, listened := 180.0, 170.0
	endedTrack := session.Current
	end := Event{
		Type: "track_end", EventID: "end-1", TrackID: endedTrack,
		ImpressionID: session.CurrentItem.ImpressionID,
		DurationSec:  &dur, ListenedSec: &listened, Reason: "completed",
	}
	var background []func()
	engine.Enqueue = func(work func()) { background = append(background, work) }
	first := engine.ApplyEvent(session, end)
	if !first.OK || first.Ignored || first.NextID == 0 || first.NextID == endedTrack {
		t.Fatalf("end=%+v", first)
	}
	if rows, err := engine.Store.LoadTasteCentroids(taste.CentroidAlgorithmVersion); err != nil || len(rows) != 0 {
		t.Fatalf("centroids before background write=%d err=%v, want none", len(rows), err)
	}
	pending := len(background)
	advanced := session.Current
	retry = engine.ApplyEvent(session, end)
	if !retry.Ignored || retry.NextID != advanced || session.Current != advanced {
		t.Fatalf("retry end should stay on %d: %+v current=%d", advanced, retry, session.Current)
	}
	second := end
	second.EventID = "end-2"
	closed := engine.ApplyEvent(session, second)
	if !closed.Ignored || closed.IgnoreReason != "already_closed" || closed.NextID != advanced || session.Current != advanced {
		t.Fatalf("second close should stay on %d: %+v current=%d", advanced, closed, session.Current)
	}
	if len(background) != pending {
		t.Fatalf("retried end enqueued more writes: got %d, want %d", len(background), pending)
	}
	for _, work := range background {
		work()
	}
	centroids, err := engine.Store.LoadTasteCentroids(taste.CentroidAlgorithmVersion)
	if err != nil || len(centroids) != 1 {
		t.Fatalf("centroids=%d err=%v, want 1 rebuilt spherical centroid", len(centroids), err)
	}
}

func TestManualSeedIsNotAlgorithmicSource(t *testing.T) {
	engine := testEngine(t)
	insertPlaybackTracks(t, engine)
	seed := int64(11)
	session := engine.Start("radio", &seed, nil)
	session.Lock()
	defer session.Unlock()
	if session.CurrentItem.Source != "manual" {
		t.Fatalf("seed source=%q, want manual", session.CurrentItem.Source)
	}
}

func TestSharePlaybackDoesNotWriteOwnerData(t *testing.T) {
	engine := testEngine(t)
	insertPlaybackTracks(t, engine)
	session := engine.StartShare()
	session.Lock()
	defer session.Unlock()
	before := append([]float32(nil), engine.Taste.Get()...)
	result := engine.ApplyEvent(session, Event{
		Type: "track_start", EventID: "share-start", TrackID: session.Current,
	})
	if !result.OK || !result.Ignored {
		t.Fatalf("share start=%+v", result)
	}
	dur, listened := 180.0, 20.0
	end := engine.ApplyEvent(session, Event{
		Type: "skip", EventID: "share-skip", TrackID: session.Current,
		DurationSec: &dur, ListenedSec: &listened, Reason: "skipped",
	})
	if !end.OK {
		t.Fatalf("share skip=%+v", end)
	}
	var history, impressions, stats int
	if err := engine.Store.DB.QueryRow(`SELECT COUNT(*) FROM listening_history`).Scan(&history); err != nil {
		t.Fatal(err)
	}
	if err := engine.Store.DB.QueryRow(`SELECT COUNT(*) FROM recommendation_impressions`).Scan(&impressions); err != nil {
		t.Fatal(err)
	}
	if err := engine.Store.DB.QueryRow(`SELECT COUNT(*) FROM track_stats`).Scan(&stats); err != nil {
		t.Fatal(err)
	}
	if history != 0 || impressions != 0 || stats != 0 {
		t.Fatalf("share wrote owner data history=%d impressions=%d stats=%d",
			history, impressions, stats)
	}
	after := engine.Taste.Get()
	if len(before) != len(after) {
		t.Fatal("share changed taste vector length")
	}
	for i := range before {
		if before[i] != after[i] {
			t.Fatalf("share changed taste: %v -> %v", before, after)
		}
	}
}

func TestDislikeAndEarlySkipStayOffPositiveTaste(t *testing.T) {
	engine := testEngine(t)
	insertPlaybackTracks(t, engine)
	seed := int64(11)
	session := engine.Start("radio", &seed, nil)
	session.Lock()
	defer session.Unlock()
	engine.Taste.UpdateEMA([]float32{1, 0}, 1, 0.5)
	before := append([]float32(nil), engine.Taste.Get()...)
	engine.ApplyEvent(session, Event{
		Type: "track_start", EventID: "s", TrackID: session.Current,
		ImpressionID: session.CurrentItem.ImpressionID,
	})
	engine.ApplyEvent(session, Event{
		Type: "dislike", EventID: "d", TrackID: session.Current,
		ImpressionID: session.CurrentItem.ImpressionID,
	})
	after := engine.Taste.Get()
	if after[0] != before[0] || after[1] != before[1] {
		t.Fatalf("dislike mutated long taste: %v -> %v", before, after)
	}
	if len(engine.TasteState.PersistentNegatives()) == 0 {
		t.Fatal("dislike should create a persistent negative prototype")
	}

	dur, listened := 180.0, 20.0
	engine.ApplyEvent(session, Event{
		Type: "skip", EventID: "sk", TrackID: session.Current,
		ImpressionID: session.CurrentItem.ImpressionID,
		DurationSec:  &dur, ListenedSec: &listened, Reason: "skipped",
	})
	if len(session.TasteState.Negative) == 0 {
		t.Fatal("early skip should stay on session negatives")
	}
}

func TestRebuildTasteCentroidsDeletesStaleRows(t *testing.T) {
	engine := testEngine(t)
	version := taste.CentroidAlgorithmVersion
	seed := func() {
		t.Helper()
		if err := engine.Store.ReplaceTasteCentroids(version, []db.TasteCentroidRow{{
			Index: 0, Vector: index.Float32Bytes([]float32{1, 0}),
			EmbeddingDim: 2, Mass: 1, SampleCount: 4, AlgorithmVersion: version,
		}}); err != nil {
			t.Fatal(err)
		}
	}
	assertGone := func() {
		t.Helper()
		rows, err := engine.Store.LoadTasteCentroids(version)
		if err != nil {
			t.Fatal(err)
		}
		if len(rows) != 0 {
			t.Fatalf("centroids=%d, want none", len(rows))
		}
	}

	t.Run("no positive samples", func(t *testing.T) {
		seed()
		engine.rebuildTasteCentroids()
		assertGone()
	})

	t.Run("samples missing from the index", func(t *testing.T) {
		seed()
		if _, err := engine.Store.DB.Exec(
			`INSERT INTO tracks(id, path, title, artist, duration, created_at, updated_at) VALUES (99, '/gone.flac', 'Gone', 'Artist', 180, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')`,
		); err != nil {
			t.Fatal(err)
		}
		requestID := db.NewID()
		if _, err := engine.Store.DB.Exec(`
INSERT INTO recommendation_requests(
  request_id, session_id, reason, policy_version, candidate_count, latency_ms, created_at, profile_id
) VALUES (?, 's-centroid', 'refill', 'test', 1, 1, '2026-10-19T00:00:00Z', ?)`,
			requestID, engine.Store.ProfileID); err != nil {
			t.Fatal(err)
		}
		if _, err := engine.Store.DB.Exec(`
INSERT INTO recommendation_impressions(
  session_id, track_id, position, score, cosine_taste, cosine_current,
  explore, new_boost, maturity, mode, shown_at, impression_id, request_id,
  source, queued_at, played_at, closed_at, outcome, listened_ratio, legacy, profile_id
) VALUES (
  's-centroid', 99, 0, 0, 0, 0, 0, 0, 'ready', 'radio', '2026-10-19T00:00:00Z', ?, ?,
  'exploit', '2026-10-19T00:00:00Z', '2026-10-19T00:00:00Z', '2026-10-19T00:00:00Z', 'finished', 0.9, 0, ?
)`, db.NewID(), requestID, engine.Store.ProfileID); err != nil {
			t.Fatal(err)
		}
		engine.rebuildTasteCentroids()
		assertGone()
	})
}

func TestNewSessionIDUniqueWithinOneClockTick(t *testing.T) {
	seen := map[string]bool{}
	for i := 0; i < 10000; i++ {
		id := newSessionID()
		if seen[id] {
			t.Fatalf("duplicate session id %q after %d ids", id, i)
		}
		seen[id] = true
	}
}
