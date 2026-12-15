package api

import (
	"net/http"
	"os"
	"sort"
	"time"
)

var morningZone = time.FixedZone("MSK", 3*60*60)

type morningTrack struct {
	ID       int64   `json:"id"`
	Title    string  `json:"title"`
	Artist   string  `json:"artist"`
	Album    string  `json:"album"`
	Duration float64 `json:"duration"`
	Artwork  string  `json:"artwork,omitempty"`
	Plays    int     `json:"plays"`
	created  time.Time
}

func (s *Server) handleMorning(w http.ResponseWriter, r *http.Request) {
	s.morningAt(w, r, time.Now())
}

func (s *Server) morningAt(w http.ResponseWriter, r *http.Request, now time.Time) {
	y, m, d := now.In(morningZone).Date()
	today := time.Date(y, m, d, 0, 0, 0, 0, morningZone)
	start := today
	if raw := r.URL.Query().Get("date"); raw != "" {
		var err error
		start, err = time.ParseInLocation(time.DateOnly, raw, morningZone)
		if err != nil || start.After(today) || start.Before(today.AddDate(0, 0, -29)) {
			writeErr(w, 400, "bad_date", "date outside morning archive")
			return
		}
	}
	end := start.Add(12 * time.Hour)
	tracks := make([]morningTrack, 0)
	for i, n := 0, s.Idx.Size(); i < n; i++ {
		t := s.Idx.MetaAt(i)
		if t.CreatedAt.Before(start) || !t.CreatedAt.Before(end) || t.CreatedAt.After(now) {
			continue
		}
		if r.Context().Err() != nil {
			return
		}
		info, err := os.Stat(t.Path)
		if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
			continue
		}
		tracks = append(tracks, morningTrack{ID: t.ID, Title: t.Title, Artist: t.Artist, Album: t.Album, Duration: t.Duration, Artwork: artworkURL(t.ID, t.ArtworkPath != ""), Plays: t.Plays, created: t.CreatedAt})
	}
	sort.Slice(tracks, func(i, j int) bool {
		if tracks[i].created.Equal(tracks[j].created) {
			return tracks[i].ID < tracks[j].ID
		}
		return tracks[i].created.Before(tracks[j].created)
	})
	writeJSON(w, map[string]any{"date": start.Format(time.DateOnly), "tracks": tracks})
}
