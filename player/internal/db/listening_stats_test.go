package db

import (
	"context"
	"testing"
	"time"
)

func TestListeningPeriodStats(t *testing.T) {
	store, _ := openTestStore(t)
	if _, err := store.DB.Exec(`INSERT INTO tracks(id,path,title,artist,created_at,updated_at)
        VALUES (1,'/one','One','Artist A','2026-01-01','2026-01-01'),
               (2,'/two','Two','Artist B','2026-01-01','2026-01-01')`); err != nil {
		t.Fatal(err)
	}
	_, profile, err := store.CreateUserWithDefaultProfile(context.Background(), "Other")
	if err != nil {
		t.Fatal(err)
	}
	other := store.ForProfile(profile.ID)
	from := time.Date(2026, 11, 2, 0, 0, 0, 0, time.UTC)
	until := from.AddDate(0, 0, 7)
	add := func(s *Store, track int64, action, source, impression, stamp string, seconds float64) {
		t.Helper()
		var imp any
		if impression != "" {
			imp = impression
		}
		_, err := s.DB.Exec(`INSERT INTO listening_history
            (profile_id, track_id, ts, source, action, session_id, duration_sec, listened_sec, impression_id)
            VALUES (?,?,?,?,?,'session',100,?,?)`,
			s.ProfileID, track, stamp, source, action, seconds, imp)
		if err != nil {
			t.Fatal(err)
		}
	}
	// Two complete listens of the same song: progress is cumulative, not additive.
	add(store, 1, "track_start", "manual", "play-1", "2026-11-03T01:00:00Z", 0)
	add(store, 1, "progress", "manual", "play-1", "2026-11-03T01:00:45Z", 45)
	add(store, 1, "track_end", "manual", "play-1", "2026-11-03T01:01:40Z", 100)
	add(store, 1, "track_start", "manual", "play-2", "2026-11-03T02:00:00Z", 0)
	add(store, 1, "track_end", "manual", "play-2", "2026-11-03T02:01:40Z", 100)
	// Two legacy plays in one session must remain separate. Includes old SQL timestamps.
	add(store, 2, "track_start", "radio", "", "2026-11-04 01:00:00", 0)
	add(store, 2, "skip", "radio", "", "2026-11-04 01:00:10", 10)
	add(store, 2, "track_start", "radio", "", "2026-11-04 02:00:00", 0)
	add(store, 2, "skip", "radio", "", "2026-11-04 02:00:20", 20)
	// Exclude another profile, share listeners, unplayed queue and out-of-period listens.
	add(other, 1, "track_end", "manual", "other", "2026-11-03T03:00:00Z", 100)
	add(store, 1, "track_end", "share", "share", "2026-11-03T03:00:00Z", 100)
	add(store, 1, "track_end", "manual", "old", "2026-10-03T03:00:00Z", 100)
	add(store, 1, "track_start", "manual", "future", "2026-11-09T00:00:00Z", 0)
	got, err := store.ListeningPeriodStats(from, until)
	if err != nil {
		t.Fatal(err)
	}
	if got.Plays != 4 || got.ListenedSeconds != 230 || got.FinishRate != 0.5 {
		t.Fatalf("totals = %+v", got)
	}
	if len(got.Tracks) != 2 || got.Tracks[0].TrackID != 1 || got.Tracks[0].Count != 2 {
		t.Fatalf("tracks = %+v", got.Tracks)
	}
	if len(got.Artists) != 2 || got.Artists[0].Artist != "Artist A" || got.Artists[0].Count != 2 {
		t.Fatalf("artists = %+v", got.Artists)
	}
	empty, err := store.ListeningPeriodStats(until.AddDate(1, 0, 0), until.AddDate(2, 0, 0))
	if err != nil || empty.Plays != 0 || empty.FinishRate != 0 || empty.Tracks == nil || empty.Artists == nil {
		t.Fatalf("empty = %+v, %v", empty, err)
	}
	// A calendar-year query includes the older listen that the weekly query omits.
	yearly, err := store.ListeningPeriodStats(time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC), until)
	if err != nil || yearly.Plays != 5 || yearly.ListenedSeconds != 330 {
		t.Fatalf("yearly = %+v, %v", yearly, err)
	}
}

func TestLegacyPlaybackErrorSuppressesOnlyItsOwnFinish(t *testing.T) {
	store, _ := openTestStore(t)
	if _, err := store.DB.Exec(`INSERT INTO tracks(id,path,title,created_at,updated_at)
		VALUES (1,'/one','One','2026-01-01','2026-01-01')`); err != nil {
		t.Fatal(err)
	}
	for i, event := range []struct {
		action  string
		seconds float64
	}{{"track_start", 0}, {"progress", 150}, {"playback_error", 170}, {"track_start", 0}, {"track_end", 180}} {
		at := time.Date(2026, 11, 4, 0, i, 0, 0, time.UTC).Format(time.RFC3339)
		if _, err := store.DB.Exec(`INSERT INTO listening_history(profile_id, track_id, ts, source, action, session_id, duration_sec, listened_sec)
			VALUES (?,1,?,'manual',?,'legacy',180,?)`, store.ProfileID, at, event.action, event.seconds); err != nil {
			t.Fatal(err)
		}
	}
	from := time.Date(2026, 11, 4, 0, 0, 0, 0, time.UTC)
	stats, err := store.ListeningPeriodStats(from, from.Add(time.Hour))
	if err != nil || stats.Plays != 2 || stats.FinishRate != 0.5 || stats.ListenedSeconds != 350 {
		t.Fatalf("stats=%+v, %v", stats, err)
	}
}

func TestYearRecapStats(t *testing.T) {
	s, _ := openTestStore(t)
	_, err := s.DB.Exec(`INSERT INTO tracks(id,path,title,artist,created_at,updated_at) VALUES
        (1,'/one','One','A','2026-01-01','2026-01-01'),
        (2,'/two','Two','A','2026-01-01','2026-01-01'),
        (3,'/three','Three','B','2026-01-01','2026-01-01'),
        (4,'/four','Four','C','2026-01-01','2026-01-01')`)
	if err != nil {
		t.Fatal(err)
	}
	add := func(id int, imp, stamp string, duration, seconds int, reason string) {
		t.Helper()
		_, err := s.DB.Exec(`INSERT INTO listening_history(profile_id,track_id,ts,source,action,session_id,duration_sec,listened_sec,impression_id,reason)
            VALUES(?,?,?,'manual','track_end','session',?,?,?,?)`, s.ProfileID, id, stamp, duration, seconds, imp, reason)
		if err != nil {
			t.Fatal(err)
		}
	}
	const early = "2026-01-31 20:59:59"
	const boundary = "2026-01-31T21:00:00Z"
	add(1, "old", early, 100, 90, "")
	add(3, "other-old", early, 100, 80, "")
	add(4, "keep", early, 20, 20, "")
	add(1, "brief", boundary, 100, 29, "")
	add(1, "partial", boundary, 20, 17, "")
	add(2, "exact", boundary, 100, 30, "")
	add(2, "short", boundary, 20, 19, "completed")
	from := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	until := from.AddDate(1, 0, 0)
	ex := RecapExclusion{ProfileID: s.ProfileID, Artists: []string{"A", "B"}, Before: time.Date(2026, 2, 1, 0, 0, 0, 0, time.FixedZone("MSK", 10800))}
	got, track, err := s.YearRecapStats(from, until, ex)
	if err != nil || got.Plays != 5 || got.ListenedSeconds != 115 || len(got.Tracks) != 2 || len(got.Artists) != 2 || got.Artists[0].Artist != "A" || got.Artists[0].Count != 2 || track == nil || track.TrackID != 2 || track.Count != 2 {
		t.Fatalf("recap=%+v clip=%+v err=%v", got, track, err)
	}
	story, err := s.RecapStory(from, until, ex, nil)
	if err != nil || story == nil || story.Plays != 3 || story.Tracks != 2 || story.First.TrackID != 4 || story.Streak != 2 || story.DayPlays != 2 || story.FirstAt != "2026-01-31 23:59" {
		t.Fatalf("story=%+v err=%v", story, err)
	}
	if c, err := s.RecapCommunity(until, ex); err != nil || c != nil {
		t.Fatalf("community=%+v err=%v", c, err)
	}
	ex.ProfileID = "unrelated"
	got, _, err = s.YearRecapStats(from, until, ex)
	if err != nil || got.Plays != 7 || len(got.Artists) != 3 || got.Artists[0].Count != 3 {
		t.Fatalf("unrelated=%+v err=%v", got, err)
	}
	for _, scope := range []string{"*", ""} {
		ex.ProfileID = scope
		got, _, err = s.YearRecapStats(from, until, ex)
		if err != nil || (scope == "*" && got.Plays != 5) || (scope == "" && got.Plays != 7) {
			t.Fatalf("scope %q: %+v err=%v", scope, got, err)
		}
	}
	raw, err := s.ListeningPeriodStats(from, until)
	if err != nil || raw.Plays != 7 || raw.Artists[0].Count != 5 {
		t.Fatalf("ordinary stats=%+v err=%v", raw, err)
	}
}
