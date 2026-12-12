package api

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
)

const recapYear = 2026

func (s *Server) recapFlag() string {
	return filepath.Join(s.Cfg.DataRoot(), "year-recap-"+strconv.Itoa(recapYear)+".enabled")
}

func (s *Server) recapPublished() bool {
	data, err := os.ReadFile(s.recapFlag())
	return err == nil && string(data) == "on\n"
}

func (s *Server) recapAllowed(r *http.Request) bool {
	p := caller(r)
	if !s.Cfg.MultiUser || p == nil || p.UserID == "" {
		return false
	}
	return s.recapPublished() || p.UserID == strings.TrimSpace(os.Getenv("MUSIK_RECAP_OWNER_USER_ID"))
}

func (s *Server) handleRecapAvailability(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, map[string]any{"available": s.recapAllowed(r), "year": recapYear})
}

// Profile-scoped, bounded snapshot of eligible clips. Avoid re-running the
// annual queries for every preload. The normal route access check still runs.
type recapClipAccess struct {
	sync.Mutex
	entries map[string]clipSet
}
type clipSet struct {
	until time.Time
	ids   map[int64]bool
}

func (a *recapClipAccess) contains(profile string, id int64) bool {
	if a == nil {
		return false
	}
	a.Lock()
	defer a.Unlock()
	v := a.entries[profile]
	return time.Now().Before(v.until) && v.ids[id]
}
func (a *recapClipAccess) remember(profile string, r yearRecap) {
	if a == nil {
		return
	}
	a.Lock()
	defer a.Unlock()
	if a.entries == nil || len(a.entries) >= 512 {
		a.entries = map[string]clipSet{}
	}
	ids := map[int64]bool{}
	for _, t := range r.Stats.Tracks {
		ids[t.TrackID] = true
	}
	if r.ArtistTrack != nil {
		ids[r.ArtistTrack.TrackID] = true
	}
	for _, t := range r.Story.Clips() {
		ids[t.TrackID] = true
	}
	a.entries[profile] = clipSet{time.Now().Add(10 * time.Minute), ids}
}

type yearRecap struct {
	Story       *db.RecapStory     `json:"story,omitempty"`
	Year        int                `json:"year"`
	Stats       db.ListeningPeriod `json:"stats"`
	ArtistTrack *db.ListeningTrack `json:"artist_track"`
}

func (s *Server) loadRecap() (yearRecap, error) {
	from := time.Date(recapYear, 1, 1, 0, 0, 0, 0, time.UTC)
	until := from.AddDate(1, 0, 0)
	var exclusion db.RecapExclusion
	if raw := strings.TrimSpace(os.Getenv("MUSIK_RECAP_2026_EXCLUSION")); raw != "" {
		if err := json.Unmarshal([]byte(raw), &exclusion); err != nil {
			return yearRecap{}, err
		}
	}
	stats, track, err := s.Store.YearRecapStats(from, until, exclusion)
	r := yearRecap{Year: recapYear, Stats: stats, ArtistTrack: track}
	if err != nil {
		return r, err
	}
	if stats.Plays > 0 {
		var vector func(int64) []float32
		if s.Idx != nil {
			vector = s.Idx.VectorForTrack
		}
		r.Story, err = s.Store.RecapStory(from, until, exclusion, vector)
		if err != nil {
			return r, err
		}
		if r.Story != nil {
			r.Story.Together, err = s.Store.RecapCommunity(until, exclusion)
			if err != nil {
				return r, err
			}
		}
	}
	s.recapAccess.remember(s.Store.ProfileID, r)
	return r, nil
}

func (s *Server) handleYearRecap(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	if !s.recapAllowed(r) {
		writeErr(w, 404, "not_found", "not found")
		return
	}
	recap, err := s.loadRecap()
	if err != nil {
		writeErr(w, 500, "recap", "recap unavailable")
		return
	}
	writeJSON(w, recap)
}

func (s *Server) handleRecapClip(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	if !s.recapAllowed(r) {
		writeErr(w, 404, "not_found", "not found")
		return
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		writeErr(w, 404, "not_found", "not found")
		return
	}
	if !s.recapAccess.contains(s.Store.ProfileID, id) {
		if _, err := s.loadRecap(); err != nil {
			writeErr(w, 500, "recap", "recap unavailable")
			return
		}
	}
	if !s.recapAccess.contains(s.Store.ProfileID, id) {
		writeErr(w, 404, "not_found", "not found")
		return
	}
	path, err := s.Store.TrackPath(id)
	if err != nil || path == "" {
		writeErr(w, 404, "not_found", "not found")
		return
	}
	clip, err := recapAudio(r.Context(), filepath.Join(s.Cfg.DataRoot(), "cache", "year-recap"), path, r.URL.Query().Get("mix") == "1")
	if err != nil {
		writeErr(w, 500, "recap_audio", "recap audio unavailable")
		return
	}
	writeJSON(w, map[string]any{"audio": clip})
}
