package apitest

import (
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
)

func TestAdaptiveProgressAndIntent(t *testing.T) {
	s := openTestServer(t)
	rows := radioCatalog(t, s)
	loadIndex(t, s, rows)
	s.Play.Warm = nil
	start := radioRequest(t, s, "POST", "/api/play", `{"track_ids":[101,102,103],"start_track_id":101}`)
	sid, tr := start.SessionID, start.Current
	playRadioTrack(t, s, sid, tr)
	for _, sec := range []int{80, 155} {
		body := fmt.Sprintf(`{"session_id":%q,"track_id":%d,"impression_id":%q,"event_id":%q,"type":"progress","listened_sec":%d,"duration_sec":180}`, sid, tr.ID, tr.ImpressionID, db.NewID(), sec)
		if rec := serve(s, jsonReq("POST", "/api/events", body)); rec.Code != 200 {
			t.Fatal(rec.Body)
		}
	}
	end := radioEvent(t, s, sid, tr, "skip", "first-end", 0)
	if end.Next.ID != 102 {
		t.Fatal(end)
	}
	if !radioEvent(t, s, sid, tr, "skip", "first-end", 0).Ignored {
		t.Fatal("duplicate event accepted")
	}
	playRadioTrack(t, s, sid, end.Next)
	radioEvent(t, s, sid, end.Next, "skip", db.NewID(), 3)
	signals, err := s.Store.RadioListens(time.Now(), true)
	if err != nil || len(signals) != 2 {
		t.Fatalf("%v %v", signals, err)
	}
	if a, b := signals[1], signals[0]; a.Outcome != "finished" || a.Seconds != 155 || a.Intent != "choice" || b.Outcome != "early_skip" || b.Seconds != 3 || b.Intent != "" {
		t.Fatal(signals)
	}
	other := *s.Store
	other.ProfileID = "unused"
	if got, err := other.RadioListens(time.Now(), true); err != nil || len(got) != 0 {
		t.Fatalf("profile leak: %v %v", got, err)
	}
}

func TestAdaptiveProfileControlsAndRadio(t *testing.T) {
	s := openTestServer(t)
	rows := radioCatalog(t, s)
	for i := range rows {
		rows[i].BPM = 60
		rows[i].HasBPM = true
	}
	loadIndex(t, s, rows)
	s.Play.Warm = nil
	for id := 101; id <= 105; id++ {
		p := radioRequest(t, s, "POST", "/api/play", fmt.Sprintf(`{"track_id":%d}`, id))
		playRadioTrack(t, s, p.SessionID, p.Current)
		radioEvent(t, s, p.SessionID, p.Current, "track_end", db.NewID(), 180)
	}
	request := func(method, path, body string) map[string]any {
		t.Helper()
		res := serve(s, jsonReq(method, path, body))
		var out map[string]any
		if res.Code != 200 || json.Unmarshal(res.Body.Bytes(), &out) != nil {
			t.Fatalf("%d: %s", res.Code, res.Body)
		}
		return out
	}
	station := func(body string) any { return request("POST", "/api/radio/start", body)["radio_mood"] }
	active := request("POST", "/api/radio/start", "{}")
	if label := active["radio_mood"]; label != "calm" {
		t.Fatalf("mood %v", label)
	}
	if label := station(`{"mood":"energy"}`); label != nil {
		t.Fatal("overrode a manual mood")
	}
	if label := station(`{"seed_track_id":101}`); label != nil {
		t.Fatal("overrode anchor")
	}
	const path = "/api/profile/explore"
	request("PUT", path, `{"adaptive_rotation":false,"auto_mood":false}`)
	if label := s.Play.Get(active["session_id"].(string)).MoodLabel; label != "" {
		t.Fatalf("stale hint after disabling: %q", label)
	}
	request("PUT", path, `{"explore_lo":0.2,"explore_hi":0.5}`)
	profile := request("GET", "/api/profile", "")
	if profile["auto_mood"] != false || profile["adaptive_rotation"] != false || station("{}") != nil {
		t.Fatal(profile)
	}
	result := request("PUT", path, `{"auto_mood":true,"reset_mood":true}`)
	if result["auto_mood"] != true || result["explore_lo"] != .2 || result["explore_hi"] != .5 || station("{}") != nil {
		t.Fatal(result)
	}
}

func TestAdaptiveRotationLongSession(t *testing.T) {
	s := openTestServer(t)
	rows := radioCatalog(t, s)
	artist := map[int64]int{}
	for i := range rows {
		artist[rows[i].ID] = i % 16
		rows[i].Artist = fmt.Sprintf("Band %d", i%16)
	}
	loadIndex(t, s, rows)
	s.Play.Warm = nil
	seen := map[int64]bool{}
	var recent []int
	start := radioRequest(t, s, "POST", "/api/radio/start", "{}")
	current := start.Current
	for n := 0; n < 24; n++ {
		if n == 8 || n == 16 {
			start = radioRequest(t, s, "POST", "/api/radio/start", "{}")
			current = start.Current
		}
		if current.ID == 0 || seen[current.ID] {
			t.Fatalf("repeat %d at %d", current.ID, n)
		}
		seen[current.ID] = true
		for _, name := range recent[max(0, len(recent)-7):] {
			if name == artist[current.ID] {
				t.Fatalf("artist %d repeated after %v", name, recent)
			}
		}
		recent = append(recent, artist[current.ID])
		playRadioTrack(t, s, start.SessionID, current)
		current = radioEvent(t, s, start.SessionID, current, "track_end", db.NewID(), 170).Next
	}
}

func TestAdaptiveRotationAcrossRadioStarts(t *testing.T) {
	s := openTestServer(t)
	rows := radioCatalog(t, s)
	for i := 1; i < 12; i++ {
		rows[i].Artist = rows[0].Artist
	}
	loadIndex(t, s, rows)
	s.Play.Warm = nil
	p := radioRequest(t, s, "POST", "/api/play", `{"track_id":101}`)
	playRadioTrack(t, s, p.SessionID, p.Current)
	radioEvent(t, s, p.SessionID, p.Current, "skip", db.NewID(), 3)
	for i := 0; i < 4; i++ {
		r := radioRequest(t, s, "POST", "/api/radio/start", "{}")
		if r.Current.ID <= 112 || len(r.Queue) == 0 {
			t.Fatalf("unexpected start %+v", r)
		}
		for _, q := range r.Queue {
			if q.TrackID <= 112 {
				t.Fatalf("recent artist in queue: %d", q.TrackID)
			}
		}
	}
	// No soft filter may take over an explicit selection.
	manual := radioRequest(t, s, "POST", "/api/play", `{"track_id":101}`)
	if manual.Current.ID != 101 {
		t.Fatal(manual)
	}
}
