package apitest

import (
	"encoding/json"
	"fmt"
	"net/http"
	"reflect"
	"testing"

	"github.com/torwin-job/musik/player/internal/db"
)

func TestStalePlaybackOccurrenceDoesNotChangeNowOrHistory(t *testing.T) {
	for _, action := range []string{"jump", "back", "advance", "repeat", "second A"} {
		t.Run(action, func(t *testing.T) {
			server := openTestServer(t)
			request := func(path, body string) radioResponse { return radioRequest(t, server, "POST", "/api/"+path, body) }
			start := request("play", `{"track_ids":[11,22,11,33]}`)
			sid, old := start.SessionID, start.Current
			jump := func(index int) radioTrack {
				return request("session/jump", fmt.Sprintf(`{"session_id":%q,"index":%d}`, sid, index)).Current
			}
			switch action {
			case "jump":
				jump(1)
			case "second A":
				jump(2)
			case "back":
				old = jump(1)
				request("session/back", fmt.Sprintf(`{"session_id":%q}`, sid))
			case "advance", "repeat":
				radioEvent(t, server, sid, old, "track_start", "start", 0)
				reason := "completed"
				if action == "repeat" {
					reason = "repeat"
				}
				request("events", fmt.Sprintf(`{"session_id":%q,"type":"track_end","reason":%q,"track_id":11,"impression_id":%q,"event_id":"end","duration_sec":180,"listened_sec":180}`, sid, reason, old.ImpressionID))
			}
			flush(server)
			sess := server.Play.Get(sid)
			beforeRow, _, err := server.Store.LoadPlaySession(sid)
			if err != nil {
				t.Fatal(err)
			}
			now := func() radioResponse { return radioRequest(t, server, "GET", "/api/now?session_id="+sid, "") }
			before := now()
			current, prev, pos, item, progress := sess.Current, sess.Prev, sess.DailyPos, sess.CurrentItem, sess.LastProgressWrite
			if before.Current.ImpressionID == "" || before.Current.ImpressionID == old.ImpressionID {
				t.Fatal("fixture did not replace occurrence")
			}
			for _, event := range []string{"track_start", "progress", "track_end", "skip", "repeat", "playback_error"} {
				kind := event
				if event == "repeat" {
					kind = "track_end"
				}
				key := "late-" + event
				body := fmt.Sprintf(`{"session_id":%q,"track_id":%d,"impression_id":%q,"type":%q,"reason":%q,"event_id":%q,"duration_sec":180,"listened_sec":180}`,
					sid, old.ID, old.ImpressionID, kind, event, key)
				var res radioResponse
				if kind == "progress" || kind == "track_start" {
					rec := serve(server, jsonReq("POST", "/api/events", body))
					var ignored struct {
						Ignored bool   `json:"ignored"`
						Reason  string `json:"reason"`
					}
					if err := json.Unmarshal(rec.Body.Bytes(), &ignored); rec.Code != http.StatusOK ||
						err != nil || !ignored.Ignored || ignored.Reason != "stale_playback" {
						t.Fatalf("%s stale response: status=%d, %s", event, rec.Code, rec.Body)
					}
				} else {
					res = request("events", body)
				}
				if kind != "progress" && kind != "track_start" && (!res.Ignored || res.Next.ImpressionID != before.Current.ImpressionID) {
					t.Errorf("%s response: %+v", event, res)
				}
				if after := now(); !reflect.DeepEqual(before, after) ||
					sess.Current != current || sess.Prev != prev || sess.DailyPos != pos ||
					!reflect.DeepEqual(sess.CurrentItem, item) || sess.LastProgressWrite != progress {
					t.Errorf("%s changed playback from %+v to %+v", event, before, after)
				}
				var history int
				if err := server.Store.DB.QueryRow("SELECT COUNT(*) FROM listening_history WHERE event_id=?", key).Scan(&history); err != nil || history != 0 {
					t.Errorf("%s history=%d, %v", event, history, err)
				}
			}
			flush(server)
			afterRow, _, err := server.Store.LoadPlaySession(sid)
			if err != nil || beforeRow != afterRow {
				t.Errorf("stale event changed persisted session, err=%v", err)
			}
		})
	}
}

func TestBackKeepsOnlyOnePendingFixedOccurrence(t *testing.T) {
	server := openTestServer(t)
	for _, tc := range []struct {
		list  string
		index int
	}{{"[11,22]", 1}, {"[11,22,11,33]", 3}} {
		start := radioRequest(t, server, "POST", "/api/play", `{"track_ids":`+tc.list+`}`)
		sid := start.SessionID
		request := func(path, body string) radioResponse { return radioRequest(t, server, "POST", "/api/"+path, body) }
		for i := 0; i < 3; i++ {
			before := request("session/jump", fmt.Sprintf(`{"session_id":%q,"index":%d}`, sid, tc.index)).Current
			radioEvent(t, server, sid, before, "track_start", fmt.Sprintf("start-%d-%d", tc.index, i), 0)
			back := request("session/back", fmt.Sprintf(`{"session_id":%q}`, sid)).Current
			if back.ID != 11 || back.ImpressionID == before.ImpressionID || server.Play.Get(sid).DailyPos != tc.index-1 {
				t.Fatal("Back lost fixed occurrence")
			}
			var pending int
			if err := server.Store.DB.QueryRow("SELECT COUNT(*) FROM recommendation_impressions WHERE session_id=? AND outcome='pending'", sid).Scan(&pending); err != nil || pending != 1 {
				t.Errorf("pending=%d, %v", pending, err)
			}
			var source, reason, outcome string
			if err := server.Store.DB.QueryRow(`SELECT i.source,r.reason FROM recommendation_impressions i JOIN recommendation_requests r ON i.request_id=r.request_id WHERE i.impression_id=?`, back.ImpressionID).Scan(&source, &reason); err != nil || source != "back" || reason != "back" {
				t.Errorf("Back source=%q reason=%q, %v", source, reason, err)
			}
			if err := server.Store.DB.QueryRow("SELECT outcome FROM recommendation_impressions WHERE impression_id=?", before.ImpressionID).Scan(&outcome); err != nil || outcome != "abandoned" {
				t.Errorf("displaced outcome=%q, %v", outcome, err)
			}
		}
		if server.Store.Dialect == db.SQLite && tc.index > 1 {
			current := radioRequest(t, server, "GET", "/api/now?session_id="+sid, "").Current
			if _, err := server.Store.DB.Exec(`CREATE TRIGGER reject_back BEFORE INSERT ON recommendation_impressions
                BEGIN SELECT RAISE(ABORT, 'test back failure'); END`); err != nil {
				t.Fatal(err)
			}
			rec := serve(server, jsonReq("POST", "/api/session/back", fmt.Sprintf(`{"session_id":%q}`, sid)))
			after := radioRequest(t, server, "GET", "/api/now?session_id="+sid, "").Current
			if rec.Code != http.StatusInternalServerError || current != after {
				t.Errorf("failed Back changed current: status=%d, %+v", rec.Code, after)
			}
			var outcome string
			if err := server.Store.DB.QueryRow("SELECT outcome FROM recommendation_impressions WHERE impression_id=?", current.ImpressionID).Scan(&outcome); err != nil || outcome != "pending" {
				t.Errorf("failed Back closed current: outcome=%q, %v", outcome, err)
			}
			if _, err := server.Store.DB.Exec("DROP TRIGGER reject_back"); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func TestLegacyQueueLifecycleWithoutIDs(t *testing.T) {
	server := openTestServer(t)
	start := radioRequest(t, server, "POST", "/api/play", `{"track_ids":[11,22,11,33]}`)
	for i, id := range []int{11, 22, 11} {
		for _, event := range []string{"track_start", "progress", "track_end"} {
			body := fmt.Sprintf(`{"session_id":%q,"track_id":%d,"type":%q,"duration_sec":180,"listened_sec":180}`, start.SessionID, id, event)
			if event != "track_end" {
				if rec := serve(server, jsonReq("POST", "/api/events", body)); rec.Code != 200 {
					t.Fatal(rec.Body)
				}
				continue
			}
			res := radioRequest(t, server, "POST", "/api/events", body)
			if event == "track_end" && (res.Ignored || res.Next.ID != []int64{22, 11, 33}[i]) {
				t.Fatal(res)
			}
		}
	}
}
