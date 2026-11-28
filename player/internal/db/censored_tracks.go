package db

import (
	"database/sql"
	"time"
)

type CensoredTrack struct {
	TrackID int64  `json:"track_id"`
	Artist  string `json:"artist"`
	Title   string `json:"title"`
}

func (s *Store) CensoredTracks() ([]CensoredTrack, error) {
	tracks, err := QueryAll(s.DB, func(rows *sql.Rows, t *CensoredTrack) error {
		return rows.Scan(&t.TrackID, &t.Artist, &t.Title)
	}, `
SELECT c.track_id, COALESCE(t.artist,''), COALESCE(t.title,'')
FROM censored_tracks c
JOIN tracks t ON t.id = c.track_id
ORDER BY c.added_at DESC, c.track_id DESC`)
	if tracks == nil {
		tracks = []CensoredTrack{}
	}
	return tracks, err
}

func (s *Store) AddCensoredTrack(trackID int64) (bool, error) {
	now := time.Now().UTC().Format("2006-01-02T15:04:05.000000000Z")
	result, err := s.DB.Exec(`
INSERT INTO censored_tracks(track_id, added_at)
SELECT id, ? FROM tracks WHERE id = ?
ON CONFLICT(track_id) DO NOTHING`, now, trackID)
	if err != nil {
		return false, err
	}
	n, err := result.RowsAffected()
	if err != nil || n != 0 {
		return n != 0, err
	}
	var found bool
	err = s.DB.QueryRow("SELECT EXISTS (SELECT 1 FROM tracks WHERE id = ?)", trackID).Scan(&found)
	return found, err
}

func (s *Store) RemoveCensoredTrack(trackID int64) (bool, error) {
	result, err := s.DB.Exec("DELETE FROM censored_tracks WHERE track_id = ?", trackID)
	if err != nil {
		return false, err
	}
	n, err := result.RowsAffected()
	return n != 0, err
}
