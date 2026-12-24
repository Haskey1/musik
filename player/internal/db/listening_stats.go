package db

import (
	"database/sql"
	"strings"
	"time"
)

type ListeningTrack struct {
	TrackID int64  `json:"track_id"`
	Title   string `json:"title"`
	Artist  string `json:"artist"`
	Count   int    `json:"count"`
}

type ListeningPeriod struct {
	ListenedSeconds float64          `json:"listened_seconds"`
	Plays           int              `json:"plays"`
	FinishRate      float64          `json:"finish_rate"`
	Tracks          []ListeningTrack `json:"tracks"`
	Artists         []ArtistCount    `json:"artists"`
}

// ListeningPeriodStats describes actual listens, including manual playback. A
// progress event contains cumulative time: take its maximum per play instead of
// summing progress and end events. Stable impression IDs deduplicate modern
// plays; track_start boundaries distinguish repeated legacy plays in a session.
func (s *Store) ListeningPeriodStats(from, until time.Time) (ListeningPeriod, error) {
	return s.listeningStats(listeningPeriodPlays+`, filtered AS (SELECT * FROM period), ranked AS (SELECT * FROM filtered) `, listeningPeriodArgs(s.ProfileID, from, until))
}

// RecapExclusion applies to exact artist credits in one profile or all profiles ("*").
type RecapExclusion struct {
	ProfileID string    `json:"profile_id"`
	Before    time.Time `json:"before"`
	Artists   []string  `json:"artists"`
}

// YearRecapStats removes test plays from the entire recap. Brief starts still
// contribute listening time but cannot determine any chart or its audio clips.
func (s *Store) YearRecapStats(from, until time.Time, exclude RecapExclusion) (ListeningPeriod, *ListeningTrack, error) {
	plays, args := s.recapQuery(from, until, exclude, false)
	stats, err := s.listeningStats(plays, args)
	if err != nil || len(stats.Artists) == 0 {
		return stats, nil, err
	}
	track, err := s.listeningArtistTrack(plays, args, stats.Artists[0].Artist)
	return stats, track, err
}

func (s *Store) recapQuery(from, until time.Time, exclude RecapExclusion, community bool) (string, []any) {
	plays := listeningPeriodPlays
	args := listeningPeriodArgs(s.ProfileID, from, until)
	if community {
		plays = periodStart + `profile_id IN (SELECT id FROM profiles WHERE deleted_at IS NULL)` + periodEnd
		args = args[1:]
	}
	if exclude.ProfileID != "" && (community || exclude.ProfileID == "*" || exclude.ProfileID == s.ProfileID) && !exclude.Before.IsZero() && len(exclude.Artists) > 0 {
		plays += `, filtered AS (SELECT p.* FROM period p WHERE `
		if community && exclude.ProfileID != "*" {
			plays += `p.profile_id<>? OR `
			args = append(args, exclude.ProfileID)
		}
		plays += `
            REPLACE(p.started_at,' ','T') >= ? OR NOT EXISTS (
                SELECT 1 FROM tracks t WHERE t.id=p.track_id AND t.artist IN (` +
			strings.TrimSuffix(strings.Repeat("?,", len(exclude.Artists)), ",") + `))) `
		args = append(args, exclude.Before.UTC().Format("2006-01-02T15:04:05"))
		for _, artist := range exclude.Artists {
			args = append(args, artist)
		}
	} else {
		plays += `, filtered AS (SELECT * FROM period) `
	}
	plays += `, ranked AS (SELECT * FROM filtered WHERE seconds>=30 OR short_done=1) `
	return plays, args
}

func (s *Store) listeningStats(plays string, args []any) (ListeningPeriod, error) {
	out := ListeningPeriod{Tracks: []ListeningTrack{}, Artists: []ArtistCount{}}
	var finished int
	err := s.DB.QueryRow(plays+`SELECT COUNT(*), COALESCE(SUM(seconds),0), COALESCE(SUM(finished),0) FROM filtered`, args...).Scan(&out.Plays, &out.ListenedSeconds, &finished)
	if err != nil {
		return out, err
	}
	if out.Plays > 0 {
		out.FinishRate = float64(finished) / float64(out.Plays)
	}

	out.Tracks, err = QueryAll(s.DB, func(rows *sql.Rows, track *ListeningTrack) error {
		return rows.Scan(&track.TrackID, &track.Title, &track.Artist, &track.Count)
	}, plays+`SELECT p.track_id, COALESCE(t.title,''), COALESCE(t.artist,''), COUNT(*)
        FROM ranked p JOIN tracks t ON t.id=p.track_id
        GROUP BY p.track_id, t.title, t.artist ORDER BY COUNT(*) DESC, p.track_id LIMIT 5`, args...)
	if err != nil {
		return out, err
	}
	out.Artists, err = QueryAll(s.DB, func(rows *sql.Rows, artist *ArtistCount) error {
		return rows.Scan(&artist.Artist, &artist.Count)
	}, plays+`SELECT t.artist, COUNT(*) FROM ranked p JOIN tracks t ON t.id=p.track_id
        WHERE COALESCE(t.artist,'') != '' GROUP BY t.artist
        ORDER BY COUNT(*) DESC, t.artist LIMIT 8`, args...)
	if out.Tracks == nil {
		out.Tracks = []ListeningTrack{}
	}
	if out.Artists == nil {
		out.Artists = []ArtistCount{}
	}
	return out, err
}

const listeningPeriodPlays = periodStart + `profile_id=?` + periodEnd

const periodStart = `WITH events AS (
        SELECT profile_id,track_id,session_id,impression_id,ts,action,duration_sec,listened_sec,reason,
            CASE WHEN action='playback_error' OR (action IN ('track_end','skip') AND EXISTS (
                SELECT 1 FROM recommendation_impressions i
                WHERE i.profile_id=h.profile_id AND i.impression_id=h.impression_id
                  AND i.outcome='abandoned' AND i.played_at IS NULL
            )) THEN 1 ELSE 0 END AS interrupted,
            SUM(CASE WHEN action='track_start' THEN 1 ELSE 0 END) OVER (
                PARTITION BY profile_id, session_id, track_id ORDER BY ts, id
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ) AS run
        FROM listening_history h
        WHERE `
const periodEnd = ` AND COALESCE(source,'') != 'share'
          AND action IN ('track_start','progress','track_end','skip','playback_error')
    ), plays AS (
        SELECT profile_id,track_id, MIN(ts) AS started_at, MIN(impression_id) AS impression,
            CASE WHEN MAX(interrupted)=0 THEN MAX(CASE WHEN action='skip' THEN 1 ELSE 0 END) ELSE 0 END AS skipped,
            CASE WHEN MAX(interrupted)=0 THEN
                MAX(CASE WHEN reason='completed' OR (duration_sec>0 AND listened_sec>=duration_sec) THEN ts END)
            END AS completed_at,
            MAX(CASE WHEN action IN ('track_start','track_end','skip')
                OR (action='playback_error' AND listened_sec>0) THEN 1 ELSE 0 END) AS started,
            CASE WHEN MAX(interrupted)=0 THEN MAX(CASE WHEN duration_sec > 0 AND duration_sec < 30 AND
                (reason='completed' OR listened_sec >= duration_sec) THEN 1 ELSE 0 END) ELSE 0 END AS short_done,
            CASE WHEN MAX(interrupted)=0 THEN MAX(CASE WHEN reason='completed' OR
                (duration_sec > 0 AND listened_sec / duration_sec >= 0.8)
                THEN 1 ELSE 0 END) ELSE 0 END AS finished,
            MAX(CASE WHEN listened_sec > 0 THEN listened_sec ELSE 0 END) AS seconds
        FROM events
        GROUP BY profile_id,track_id, COALESCE(NULLIF(impression_id,''),
            'legacy:' || COALESCE(session_id,'') || ':' || CAST(run AS TEXT))
    ), period AS (
        SELECT * FROM plays WHERE started=1 AND REPLACE(started_at,' ','T') >= ? AND REPLACE(started_at,' ','T') < ?
    ) `

func listeningPeriodArgs(profile string, from, until time.Time) []any {
	return []any{profile, from.UTC().Format("2006-01-02T15:04:05"), until.UTC().Format("2006-01-02T15:04:05")}
}

func (s *Store) listeningArtistTrack(plays string, args []any, artist string) (*ListeningTrack, error) {
	var track ListeningTrack
	args = append(args, artist)
	err := s.DB.QueryRow(plays+`SELECT p.track_id, COALESCE(t.title,''), t.artist, COUNT(*)
        FROM ranked p JOIN tracks t ON t.id=p.track_id WHERE t.artist=?
        GROUP BY p.track_id, t.title, t.artist ORDER BY COUNT(*) DESC, p.track_id LIMIT 1`, args...).
		Scan(&track.TrackID, &track.Title, &track.Artist, &track.Count)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return &track, nil
}
