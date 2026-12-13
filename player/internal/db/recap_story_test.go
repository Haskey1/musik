package db

import (
	"context"
	"testing"
	"time"
)

func TestRecapStoryTimeline(t *testing.T) {
	start := recapTime("2026-01-30T16:00:00Z")
	like := start.Add(4 * 24 * time.Hour)
	p := storyPlay{ListeningTrack: ListeningTrack{TrackID: 1, Title: "One", Artist: "Artist"}, at: start, liked: like, skip: true}
	events := []storyPlay{p}
	for j := 0; j < 6; j++ {
		id := int64(1 + j%2)
		at := start.AddDate(0, 0, j).Add(time.Minute)
		events = append(events, storyPlay{ListeningTrack: ListeningTrack{TrackID: id, Title: "Song", Artist: "Artist"},
			at: at, completed: at.Add(90 * time.Second), liked: like, album: "Album", credit: "Artist", genres: "Hip-Hop · Rap/Hip Hop · Rock",
			mode: "minor", seconds: 90, bpm: float64(110 + j), radio: true, qualified: true})
	}
	got := buildStory(events, nil)
	if got == nil || got.Plays != 6 || got.Discoveries != 2 || got.SecondChance == nil || got.SecondChance.TrackID != 1 || got.Skips != 1 ||
		got.Streak != 6 || got.Visits != 3 || got.Hours[19] != 6 || got.Tempo != 113 || got.MinorPercent == nil || *got.MinorPercent != 100 ||
		got.AlbumTracks != 2 || got.AlbumPlays != 6 || len(got.Months) != 2 || got.Months[1].Plays != 4 || len(got.Genres) != 2 {
		t.Fatalf("timeline: %+v", got)
	}
	events[1].liked = start
	got = buildStory(events, nil)
	if got.SecondChance != nil || got.Discoveries != 1 {
		t.Fatal("favorite before first listen counted as discovery or second chance")
	}
	if buildStory(events[:1], nil) != nil {
		t.Fatal("brief skip produced a story")
	}
}

func TestRecapStoryRequiresPositiveOutlier(t *testing.T) {
	var events []storyPlay
	for i := range 12 {
		events = append(events, storyPlay{ListeningTrack: ListeningTrack{TrackID: int64(i + 1)}, at: recapTime("2026-02-01T10:00:00Z"), qualified: true})
	}
	vector := func(id int64) []float32 {
		if id == 12 {
			return []float32{0, 1}
		}
		return []float32{1, 0}
	}
	if got := buildStory(events, vector); got.Surprise != nil {
		t.Fatal("unliked outlier selected")
	}
	events[11].liked = recapTime("2026-04-04T00:00:00Z")
	got := buildStory(events, vector)
	if got.Surprise == nil || got.Surprise.TrackID != 12 || got.Typical == nil || got.Typical.TrackID == 12 {
		t.Fatalf("profile: %+v", got)
	}
}

func TestRecapCommunitySeparatesProfiles(t *testing.T) {
	s, _ := openTestStore(t)
	if _, err := s.DB.Exec(`INSERT INTO tracks(id,path,title,artist,created_at,updated_at) VALUES (9,'/nine','Nine','Artist','2026-01-01','2026-01-01')`); err != nil {
		t.Fatal(err)
	}
	var first string
	for _, name := range []string{"One", "Two", "Three"} {
		_, p, err := s.CreateUserWithDefaultProfile(context.Background(), name)
		if err != nil {
			t.Fatal(err)
		}
		if first == "" {
			first = p.ID
		}
		_, err = s.DB.Exec(`INSERT INTO listening_history(profile_id,track_id,ts,source,action,session_id,listened_sec)
 VALUES(?,9,'2026-01-01T21:40:00Z','manual','track_end','same',1200)`, p.ID)
		if err != nil {
			t.Fatal(err)
		}
	}
	until := time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC)
	c, err := s.RecapCommunity(until, RecapExclusion{})
	if err != nil || c == nil || c.Plays != 3 || c.Hours != 1 || c.Tracks != 1 || c.Since != "2026-01-02" {
		t.Fatalf("counts: %+v %v", c, err)
	}
	// Unplayed catalog entries count, inactive files and duplicate copies do not.
	if _, err := s.DB.Exec(`INSERT INTO tracks(id,path,title,artist,created_at,updated_at,is_active,is_duplicate_of) VALUES
 (10,'/ten','Ten','Artist','2026-01-01','2026-01-01',1,NULL),
 (11,'/old','Old','Artist','2026-01-01','2026-01-01',0,NULL),
 (12,'/copy','Nine','Artist','2026-01-01','2026-01-01',1,9)`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.Exec(`INSERT INTO listening_history(profile_id,track_id,ts,source,action,session_id,listened_sec)
 VALUES(?,9,'2026-02-01T10:00:00Z','manual','skip','short',12)`, first); err != nil {
		t.Fatal(err)
	}
	c, err = s.RecapCommunity(until, RecapExclusion{})
	if err != nil || c == nil || c.Plays != 4 || c.Tracks != 2 || c.Hours != 1 {
		t.Fatalf("community totals: %+v %v", c, err)
	}
	c, err = s.RecapCommunity(until, RecapExclusion{ProfileID: first, Before: until, Artists: []string{"Artist"}})
	if err != nil || c != nil {
		t.Fatalf("small cohort disclosed: %+v %v", c, err)
	}
}
