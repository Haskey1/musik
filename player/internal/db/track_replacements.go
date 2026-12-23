package db

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

type TrackReplacementCandidate struct {
	Channel  string  `json:"channel,omitempty"`
	VideoID  string  `json:"video_id,omitempty"`
	ID       int     `json:"id"`
	Title    string  `json:"title"`
	Source   string  `json:"source"`
	Format   string  `json:"format"`
	Duration float64 `json:"duration"`
}

type TrackReplacement struct {
	TrackID    int64                       `json:"track_id"`
	Artist     string                      `json:"artist"`
	Title      string                      `json:"title"`
	Duration   float64                     `json:"duration"`
	Status     string                      `json:"status"`
	Revision   string                      `json:"revision"`
	Candidates []TrackReplacementCandidate `json:"candidates"`
	Selected   *int                        `json:"selected,omitempty"`
}

func (s *Store) TrackReplacements(ctx context.Context, id int64) ([]TrackReplacement, error) {
	rows, err := s.DB.QueryContext(ctx, `
		SELECT t.id, COALESCE(t.artist,''), COALESCE(t.title,''), COALESCE(t.duration,0),
		       COALESCE(r.status,'queued'), COALESCE(r.revision,''), COALESCE(r.candidates,'[]'), r.selected
		FROM tracks t LEFT JOIN censored_tracks c ON c.track_id = t.id
		LEFT JOIN track_replacements r ON r.track_id = t.id AND (r.mark = c.added_at
			OR (c.track_id IS NULL AND r.status IN ('replaced', 'applying')))
		WHERE t.is_active = 1 AND (c.track_id IS NOT NULL OR r.track_id IS NOT NULL)
			AND (? = 0 OR t.id = ?)
		ORDER BY CASE WHEN r.status = 'review' THEN 0 WHEN r.status = 'replaced' THEN 2 ELSE 1 END,
			COALESCE(r.updated_at,c.added_at) DESC, t.id DESC`, id, id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	tracks := []TrackReplacement{}
	for rows.Next() {
		var track TrackReplacement
		var candidates string
		var selected sql.NullInt64
		if err := rows.Scan(&track.TrackID, &track.Artist, &track.Title, &track.Duration,
			&track.Status, &track.Revision, &candidates, &selected); err != nil {
			return nil, err
		}
		if err := json.Unmarshal([]byte(candidates), &track.Candidates); err != nil {
			return nil, err
		}
		if selected.Valid {
			id := int(selected.Int64)
			track.Selected = &id
		}
		tracks = append(tracks, track)
	}
	return tracks, rows.Err()
}

func (s *Store) ChangeTrackReplacement(ctx context.Context, trackID int64, revision, action string, candidateID int) (bool, error) {
	var selected any
	var status, permitted string
	switch action {
	case "approve":
		status, permitted, selected = "applying", "review", candidateID
	case "reject":
		status, permitted = "rejected", "review"
	case "retry_search":
		status, permitted = "queued", "not_found"
	case "retry_apply":
		status, permitted, selected = "applying", "apply_failed", candidateID
	}
	result, err := s.DB.ExecContext(ctx, `
		UPDATE track_replacements
		SET status = ?, selected = ?, lease_until = 0, updated_at = ?
		WHERE track_id = ? AND revision = ?
		  AND (status = ? OR (? = 'retry_search' AND status IN ('search_failed', 'rejected', 'apply_failed')))
		  AND EXISTS (SELECT 1 FROM censored_tracks c WHERE c.track_id = ? AND c.added_at = track_replacements.mark)
	`, status, selected, time.Now().UTC().Format(time.RFC3339Nano), trackID, revision, permitted, action, trackID)
	if err != nil {
		return false, err
	}
	n, err := result.RowsAffected()
	return n == 1, err
}
