package db

import "database/sql"

const RadioOpeningSize = 5

type RadioOpeningTrack struct {
	SessionID string
	TrackID   int64
}

// RecentRadioOpenings uses the first accepted track_start per impression, in
// playback order. The start request identifies the station even if its first
// proposed song was never played.
func (s *Store) RecentRadioOpenings() ([]RadioOpeningTrack, error) {
	return QueryAll(s.DB, func(rows *sql.Rows, row *RadioOpeningTrack) error {
		return rows.Scan(&row.SessionID, &row.TrackID)
	}, `
WITH personal_sessions AS (
  SELECT i.session_id
  FROM recommendation_impressions i
  JOIN recommendation_requests r ON r.profile_id=i.profile_id AND r.request_id=i.request_id
  WHERE i.profile_id=? AND i.mode='radio' AND i.source='radio_start' AND r.reason='radio_start'
    AND (
      i.features_json LIKE '%"personal_radio":true%'
      OR (
        i.features_json NOT LIKE '%"personal_radio":false%'
        AND NOT EXISTS (
          SELECT 1 FROM recommendation_impressions q
          JOIN recommendation_requests qr ON qr.profile_id=q.profile_id AND qr.request_id=q.request_id
          WHERE q.profile_id=i.profile_id AND q.session_id=i.session_id AND qr.reason='radio_start'
            AND (q.features_json LIKE '%"mood_preset":%' OR q.features_json LIKE '%"context_ids":%')
        )
      )
    )
  GROUP BY i.session_id
), starts AS (
  SELECT i.session_id, i.track_id, MIN(h.id) AS start_id
  FROM personal_sessions p
  JOIN recommendation_impressions i ON i.profile_id=? AND i.session_id=p.session_id
  JOIN listening_history h ON h.profile_id=i.profile_id AND h.impression_id=i.impression_id
    AND h.session_id=i.session_id AND h.track_id=i.track_id AND h.action='track_start'
  WHERE i.played_at IS NOT NULL AND i.legacy=0
  GROUP BY i.session_id, i.track_id, i.impression_id
), recent AS (
  SELECT session_id, MIN(start_id) AS first_start FROM starts
  GROUP BY session_id ORDER BY first_start DESC LIMIT 4
), opening AS (
  SELECT starts.session_id, track_id, first_start,
         ROW_NUMBER() OVER (PARTITION BY starts.session_id ORDER BY start_id) AS position
  FROM starts JOIN recent ON recent.session_id=starts.session_id
)
SELECT session_id, track_id FROM opening WHERE position <= ?
ORDER BY first_start DESC, position
`, s.ProfileID, s.ProfileID, RadioOpeningSize)
}

// RadioInterestTracks supplements learned centroids with explicit favorites,
// likes and finished plays, including those outside recommendation training.
func (s *Store) RadioInterestTracks() ([]int64, error) {
	return QueryAll(s.DB, func(rows *sql.Rows, id *int64) error {
		return rows.Scan(id)
	}, `
SELECT track_id FROM (
  SELECT track_id, 0 AS priority, added_at AS recent FROM favorites WHERE profile_id=?
  UNION ALL
  SELECT track_id, CASE WHEN likes > 0 THEN 1 ELSE 2 END, updated_at
  FROM track_stats WHERE profile_id=? AND (likes > 0 OR finishes > 0) AND dislikes=0
) signals
GROUP BY track_id ORDER BY MIN(priority), MAX(recent) DESC, track_id LIMIT 100
`, s.ProfileID, s.ProfileID)
}
