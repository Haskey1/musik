package db

import (
	"database/sql"
	"time"
)

// RadioListen describes one accepted, completed occurrence, never an offer.
// Choice is recorded on start so an automatic album advance isn't "manual".
type RadioListen struct {
	TrackID         int64
	At              time.Time
	Outcome, Intent string
	Ratio, Seconds  float64
	Liked           bool
}

// Newest first. Only the two-hour mood window needs the additional event data.
// Include the preceding month to establish a skip streak even near the end
// of a 30-day rest. The cap bounds work on very large or automated profiles.
func (s *Store) RadioListens(now time.Time, withRotation bool) ([]RadioListen, error) {
	recent := now.UTC().Add(-2 * time.Hour).Format(time.RFC3339Nano)
	since := recent
	if withRotation {
		since = now.UTC().Add(-60 * 24 * time.Hour).Format(time.RFC3339Nano)
	}
	return QueryAll(s.DB, func(rows *sql.Rows, v *RadioListen) error {
		var ts string
		if err := rows.Scan(&v.TrackID, &ts, &v.Outcome, &v.Intent, &v.Ratio, &v.Seconds, &v.Liked); err != nil {
			return err
		}
		at, err := time.Parse(time.RFC3339Nano, ts)
		v.At = at
		return err
	}, `
 SELECT i.track_id,i.closed_at,i.outcome,COALESCE(i.play_intent,''),COALESCE(i.listened_ratio,0),
 CASE WHEN i.closed_at>=? THEN COALESCE((
   SELECT MAX(h.listened_sec) FROM listening_history h WHERE h.profile_id=i.profile_id AND h.impression_id=i.impression_id
   AND h.action IN ('track_end','skip') AND h.ts=i.closed_at),-1) ELSE -1 END,
 CASE WHEN i.closed_at>=? AND EXISTS(
   SELECT 1 FROM listening_history l WHERE l.profile_id=i.profile_id AND l.impression_id=i.impression_id
   AND l.action='like' AND l.ts>=i.played_at AND l.ts<=i.closed_at) THEN 1 ELSE 0 END
 FROM recommendation_impressions i WHERE i.profile_id=? AND i.legacy=0 AND i.played_at IS NOT NULL
 AND i.closed_at>=? AND i.outcome IN ('finished','partial','early_skip') AND i.mode!='share'
 ORDER BY i.closed_at DESC,i.id DESC LIMIT 10000`,
		recent, recent, s.ProfileID, since)
}
