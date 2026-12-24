package apitest

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/torwin-job/musik/player/internal/api"
	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/queue"
)

type radioTrack struct {
	PlaybackV2   bool   `json:"playback_v2"`
	ID           int64  `json:"id"`
	ImpressionID string `json:"impression_id"`
	Stream       string `json:"stream"`
}

type radioResponse struct {
	SessionID string       `json:"session_id"`
	Personal  bool         `json:"personal_radio"`
	Current   radioTrack   `json:"current"`
	Next      radioTrack   `json:"next"`
	Queue     []queue.Item `json:"queue"`
	Ignored   bool         `json:"ignored"`
}

func radioRequest(t *testing.T, server *api.Server, method, path, body string) radioResponse {
	t.Helper()
	rec := serve(server, jsonReq(method, path, body))
	if rec.Code != 200 {
		t.Fatalf("%s %s: %d %s", method, path, rec.Code, rec.Body)
	}
	var response radioResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
		t.Fatal(err)
	}
	return response
}

func radioEvent(t *testing.T, server *api.Server, session string, track radioTrack, event, eventID string, seconds int) radioResponse {
	t.Helper()
	body := fmt.Sprintf(
		`{"session_id":%q,"track_id":%d,"impression_id":%q,"type":%q,"event_id":%q,"listened_sec":%d,"duration_sec":180}`,
		session, track.ID, track.ImpressionID, event, eventID, seconds)
	if event == "track_start" {
		if rec := serve(server, jsonReq("POST", "/api/events", body)); rec.Code != 200 {
			t.Fatalf("track_start: %d %s", rec.Code, rec.Body)
		}
		return radioResponse{}
	}
	return radioRequest(t, server, "POST", "/api/events", body)
}

func playRadioTrack(t *testing.T, server *api.Server, session string, track radioTrack) {
	t.Helper()
	req := jsonReq("GET", track.Stream, "")
	req.Header.Set("Range", "bytes=0-3")
	if response := serve(server, req); response.Code != 206 || response.Body.String() != "fLaC" {
		t.Fatalf("stream %d: status %d, body %q", track.ID, response.Code, response.Body.String())
	}
	radioEvent(t, server, session, track, "track_start", db.NewID(), 0)
}

func radioCatalog(t *testing.T, server *api.Server) []db.TrackRow {
	t.Helper()
	dir := t.TempDir()
	var rows []db.TrackRow
	for group, vector := range [][]float32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}} {
		for i := 1; i <= 20; i++ {
			id := int64((group+1)*100 + i)
			title, artist := fmt.Sprintf("Song %d", id), fmt.Sprintf("Artist %d", id)
			if id == 220 {
				title, artist = "Song 201", "Artist 201"
			}
			path := filepath.Join(dir, fmt.Sprintf("%d.flac", id))
			if err := os.WriteFile(path, []byte("fLaC test playback data"), 0o600); err != nil {
				t.Fatal(err)
			}
			if _, err := server.Store.DB.Exec(`
INSERT INTO tracks(id, path, title, artist, duration, created_at, updated_at)
VALUES (?,?,?,?,180,'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')`, id, path, title, artist); err != nil {
				t.Fatal(err)
			}
			rows = append(rows, db.TrackRow{ID: id, Path: path, Title: title, Artist: artist, Duration: 180,
				Embedding: index.Float32Bytes(vector), Dim: 3, ClusterID: i % 3})
		}
	}
	for _, id := range []int64{101, 201} {
		if err := server.Store.FavoritesAdd(id); err != nil {
			t.Fatal(err)
		}
	}
	return rows
}

func TestPersonalRadioSkipsReplacePrefetchedHead(t *testing.T) {
	for _, tc := range []struct {
		name        string
		secondEvent string
		seconds     int
		distant     bool
		wantChange  bool
	}{
		{"two early skips", "skip", 8, false, true},
		{"late second skip", "skip", 90, false, false},
		{"natural end", "track_end", 180, false, false},
		{"distant second track", "skip", 8, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			server := openTestServer(t)
			rows := radioCatalog(t, server)
			// Start with an already offered queue of sound A, across artists and
			// catalog clusters. The alternate direction arrives before any skip.
			loadIndex(t, server, rows[:20])
			server.Play.Warm = nil
			start := radioRequest(t, server, "POST", "/api/radio/start", "{}")
			if !start.Personal || len(start.Queue) < 3 {
				t.Fatalf("expected a prefetched personal queue: %+v", start)
			}
			if tc.distant {
				// Give the prefetched second track a different sound while
				// retaining the queue and impressions built by the server.
				rows[start.Queue[0].TrackID-101].Embedding = rows[20].Embedding
			}
			loadIndex(t, server, rows)
			server.Play.Warm = nil
			playRadioTrack(t, server, start.SessionID, start.Current)
			firstID := db.NewID()
			first := radioEvent(t, server, start.SessionID, start.Current, "skip", firstID, 8)
			if first.Next.ID != start.Queue[0].TrackID {
				t.Fatalf("first skip changed direction: next %d, prefetched %d", first.Next.ID, start.Queue[0].TrackID)
			}
			replay := radioEvent(t, server, start.SessionID, start.Current, "skip", firstID, 8)
			if !replay.Ignored || replay.Next != first.Next {
				t.Fatalf("duplicate advanced the radio: %+v", replay)
			}
			secondTrack, oldQueue := first.Next, first.Queue
			playRadioTrack(t, server, start.SessionID, secondTrack)
			after := radioEvent(t, server, start.SessionID, secondTrack, tc.secondEvent, db.NewID(), tc.seconds)
			if !tc.wantChange {
				if len(oldQueue) == 0 || after.Next.ID != oldQueue[0].TrackID {
					t.Fatalf("direction changed after %s: next=%d queue=%v", tc.name, after.Next.ID, oldQueue)
				}
				return
			}
			for i := 0; i < 5; i++ {
				if after.Next.ID/100 != 2 || after.Next.ImpressionID == "" {
					t.Fatalf("shift position %d: expected the favorite direction B, got %+v", i+1, after.Next)
				}
				playRadioTrack(t, server, start.SessionID, after.Next)
				after = radioEvent(t, server, start.SessionID, after.Next, "track_end", db.NewID(), 180)
			}
			sess := server.Play.Get(start.SessionID)
			if sess.Personal.Remaining != 0 || len(sess.Personal.Avoid) != 0 || len(sess.TasteState.Negative) != 0 {
				t.Fatal("direction change did not expire after five positions")
			}
			flush(server)
		})
	}
}

func TestPersonalRadioOpeningUsesPlayedSessionsAndPreservesResume(t *testing.T) {
	server := openTestServer(t)
	rows := radioCatalog(t, server)
	loadIndex(t, server, rows[:20])
	server.Play.Warm = nil
	// Three synthetic mornings with five actual starts in the same sound.
	for morning := 0; morning < 3; morning++ {
		session := radioRequest(t, server, "POST", "/api/radio/start", "{}")
		next := session.Current
		for i := 0; i < 5; i++ {
			playRadioTrack(t, server, session.SessionID, next)
			next = radioEvent(t, server, session.SessionID, next, "track_end", db.NewID(), 180).Next
		}
	}
	loadIndex(t, server, rows)
	server.Play.Warm = nil
	// Offered-only sessions must not push the three played sessions out.
	for i := 0; i < 5; i++ {
		radioRequest(t, server, "POST", "/api/radio/start", "{}")
	}
	history, err := server.Store.RecentRadioOpenings()
	if err != nil || len(history) != 15 {
		t.Fatalf("opening history length=%d err=%v", len(history), err)
	}
	if _, err := server.Store.InsertListen(201, "track_start", "manual", "", "", nil, nil, nil); err != nil {
		t.Fatal(err)
	}
	// Exclude the recently played track and its artist/title copy.
	directions := map[int64]bool{}
	for run := 0; run < 6; run++ {
		session := radioRequest(t, server, "POST", "/api/radio/start", "{}")
		if session.Current.ID == 201 || session.Current.ID == 220 || session.Current.ID/100 == 3 {
			t.Fatalf("start %d used recent, duplicate or unliked sound: %d", run, session.Current.ID)
		}
		if run == 0 && session.Current.ID/100 != 2 {
			t.Fatalf("similar recordings dominated the opening: %d", session.Current.ID)
		}
		directions[session.Current.ID/100] = true
		for _, track := range session.Queue {
			if track.TrackID == 201 || track.TrackID == 220 {
				t.Fatalf("recent recording or copy offered tentatively: %d", track.TrackID)
			}
		}
		playRadioTrack(t, server, session.SessionID, session.Current)
		// Resuming by ID must return the same current impression and queue.
		before := radioRequest(t, server, "GET", "/api/now?session_id="+session.SessionID, "")
		flush(server)
		restarted := api.New(server.Cfg, server.Store, server.Idx, server.Taste, nil)
		restarted.Play.Warm = nil
		after := radioRequest(t, restarted, "GET", "/api/now?session_id="+session.SessionID, "")
		if before.SessionID != session.SessionID || after.Current != session.Current || !reflect.DeepEqual(before, after) {
			t.Fatalf("restore changed the existing session: before=%+v after=%+v", before, after)
		}
		if run == 0 {
			next := session.Current
			for position := 2; position <= db.RadioOpeningSize; position++ {
				next = radioEvent(t, server, session.SessionID, next, "track_end", db.NewID(), 180).Next
				if next.ID/100 != 2 || next.ID == 201 || next.ID == 220 {
					t.Fatalf("opening position %d: unexpected song %d", position, next.ID)
				}
				playRadioTrack(t, server, session.SessionID, next)
			}
		}
	}
	if len(directions) != 2 {
		t.Fatalf("consecutive new sessions stayed in one sound: %v", directions)
	}
	flush(server)
}
