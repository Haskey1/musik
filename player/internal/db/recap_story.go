package db

import (
	"math"
	"sort"
	"strings"
	"time"
)

// Story dates use the installation's Moscow calendar. The annual query
// retains the same UTC boundaries as the original charts.
var recapZone = time.FixedZone("MSK", 3*3600)

type RecapStory struct {
	Together     *RecapCommunity  `json:"together,omitempty"`
	First        *ListeningTrack  `json:"first,omitempty"`
	FirstAt      string           `json:"first_at"`
	Plays        int              `json:"plays"`
	Tracks       int              `json:"tracks"`
	Artists      int              `json:"artists"`
	Singles      int              `json:"singles"`
	Days         []string         `json:"days"`
	Streak       int              `json:"streak"`
	StreakEnd    string           `json:"streak_end"`
	Hours        [24]int          `json:"hours"`
	BestDay      string           `json:"best_day"`
	DaySeconds   int              `json:"day_seconds"`
	DayPlays     int              `json:"day_plays"`
	DayTrack     *ListeningTrack  `json:"day_track,omitempty"`
	Tempo        int              `json:"tempo"`
	MinorPercent *int             `json:"minor_percent,omitempty"`
	GenreCount   int              `json:"genre_count"`
	Genres       []string         `json:"genres,omitempty"`
	Typical      *ListeningTrack  `json:"typical,omitempty"`
	Surprise     *ListeningTrack  `json:"surprise,omitempty"`
	SecondChance *ListeningTrack  `json:"second_chance,omitempty"`
	Skips        int              `json:"skips"`
	Companion    *ListeningTrack  `json:"companion,omitempty"`
	Visits       int              `json:"visits"`
	Discoveries  int              `json:"discoveries"`
	Radio        []ListeningTrack `json:"radio,omitempty"`
	Album        string           `json:"album"`
	AlbumArtist  string           `json:"album_artist"`
	AlbumPlays   int              `json:"album_plays"`
	AlbumTracks  int              `json:"album_tracks"`
	AlbumTrack   *ListeningTrack  `json:"album_track,omitempty"`
	Months       []RecapMonth     `json:"months,omitempty"`
}
type RecapMonth struct {
	Month int            `json:"month"`
	Plays int            `json:"plays"`
	Track ListeningTrack `json:"track"`
}
type RecapCommunity struct {
	Since  string `json:"since"`
	Plays  int    `json:"plays"`
	Hours  int    `json:"hours"`
	Tracks int    `json:"tracks"`
}

func (r *RecapStory) Clips() []ListeningTrack {
	if r == nil {
		return nil
	}
	out := append([]ListeningTrack{}, r.Radio...)
	for _, t := range []*ListeningTrack{r.First, r.DayTrack, r.Typical, r.Surprise, r.SecondChance, r.Companion, r.AlbumTrack} {
		if t != nil {
			out = append(out, *t)
		}
	}
	for _, m := range r.Months {
		out = append(out, m.Track)
	}
	return out
}

func recapTime(s string) time.Time {
	s = strings.Replace(s, " ", "T", 1)
	t, err := time.Parse(time.RFC3339Nano, s)
	if err != nil {
		t, _ = time.Parse("2006-01-02T15:04:05", s)
	}
	return t.In(recapZone)
}

func (s *Store) RecapCommunity(until time.Time, ex RecapExclusion) (*RecapCommunity, error) {
	q, args := s.recapQuery(time.Date(1, 1, 1, 0, 0, 0, 0, time.UTC), until, ex, true)
	var c RecapCommunity
	var people int
	var seconds float64
	// Match personal totals, including skips. The 30s threshold is for rankings only.
	err := s.DB.QueryRow(q+`SELECT COUNT(DISTINCT CASE WHEN r.seconds>=30 OR r.short_done=1 THEN p.owner_user_id END),
 COALESCE(MIN(r.started_at),''),COUNT(*),
 COALESCE(SUM(r.seconds),0),(SELECT COUNT(*) FROM tracks WHERE is_active=1 AND is_duplicate_of IS NULL)
 FROM filtered r JOIN profiles p ON p.id=r.profile_id`, args...).Scan(&people, &c.Since, &c.Plays, &seconds, &c.Tracks)
	if err != nil || people < 3 {
		return nil, err
	}
	c.Since = recapTime(c.Since).Format(time.DateOnly)
	c.Hours = int(seconds / 3600)
	return &c, nil
}

type storyPlay struct {
	ListeningTrack
	at, completed, liked        time.Time
	album, credit, genres, mode string
	seconds, bpm                float64
	radio, skip, qualified      bool
}

func (s *Store) RecapStory(from, until time.Time, ex RecapExclusion, vector func(int64) []float32) (*RecapStory, error) {
	q, args := s.recapQuery(from, until, ex, false)
	rows, err := s.DB.Query(q+`SELECT p.track_id,COALESCE(t.title,''),COALESCE(t.artist,''),p.started_at,p.seconds,
 p.short_done,p.skipped,COALESCE(p.completed_at,''),COALESCE(f.added_at,''),COALESCE(i.mode,''),
 COALESCE(t.album,''),COALESCE(NULLIF(t.album_artist,''),t.artist,''),COALESCE(a.bpm,0),COALESCE(a.mode,''),COALESCE(`+s.Dialect.GenreNames("p.track_id")+`,'')
 FROM filtered p JOIN tracks t ON t.id=p.track_id
 LEFT JOIN features a ON a.track_id=p.track_id
 LEFT JOIN favorites f ON f.track_id=p.track_id AND f.profile_id=p.profile_id
 LEFT JOIN recommendation_impressions i ON i.impression_id=p.impression AND i.profile_id=p.profile_id AND i.track_id=p.track_id
 ORDER BY REPLACE(p.started_at,' ','T'),p.track_id`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var events []storyPlay
	for rows.Next() {
		var p storyPlay
		var at, completed, liked, mode string
		var short, skipped int
		if err := rows.Scan(&p.TrackID, &p.Title, &p.Artist, &at, &p.seconds, &short, &skipped, &completed, &liked, &mode, &p.album, &p.credit, &p.bpm, &p.mode, &p.genres); err != nil {
			return nil, err
		}
		p.at, p.completed, p.liked = recapTime(at), recapTime(completed), recapTime(liked)
		if !p.liked.Before(until) {
			p.liked = time.Time{}
		}
		p.radio = mode == "radio"
		p.qualified = p.seconds >= 30 || short == 1
		p.skip = skipped == 1 && !p.qualified
		if !p.at.IsZero() {
			events = append(events, p)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return buildStory(events, vector), nil
}

type storyGroup struct {
	count   int
	seconds float64
	tracks  map[int64]int
	leader  int64
}

func (g *storyGroup) add(p storyPlay) {
	if g.tracks == nil {
		g.tracks = map[int64]int{}
	}
	g.count++
	g.seconds += p.seconds
	g.tracks[p.TrackID]++
	if g.tracks[p.TrackID] > g.tracks[g.leader] {
		g.leader = p.TrackID
	}
}

func (g *storyGroup) betterAlbum(previous *storyGroup) bool {
	if previous == nil || g.count != previous.count {
		return previous == nil || g.count > previous.count
	}
	if g.seconds != previous.seconds {
		return g.seconds > previous.seconds
	}
	if len(g.tracks) != len(previous.tracks) {
		return len(g.tracks) > len(previous.tracks)
	}
	return g.leader < previous.leader
}

type storySong struct {
	ListeningTrack
	days                       int
	last                       string
	skips, prior               int
	discovered, changed, liked bool
	completed                  int
}

func genreName(name string) string {
	name = strings.TrimSpace(name)
	switch strings.ToLower(name) {
	case "rap/hip hop", "hip hop", "hip-hop", "hiphop", "rap":
		return "Хип-хоп"
	case "electronic", "electronica":
		return "Электроника"
	case "pop":
		return "Поп"
	case "rock":
		return "Рок"
	case "alternative":
		return "Альтернатива"
	}
	return name
}

func buildStory(events []storyPlay, vector func(int64) []float32) *RecapStory {
	r := &RecapStory{}
	songs := map[int64]*storySong{}
	var ordered []*storySong
	artists := map[string]bool{}
	type albumKey struct{ artist, title string }
	albums := map[albumKey]*storyGroup{}
	months := [13]map[string]*storyGroup{}
	days := map[string]*storyGroup{}
	genres := map[string]int{}
	var tempos []float64
	var minor, modes, tagged, streak int
	var last time.Time
	for _, p := range events {
		t := songs[p.TrackID]
		if t == nil {
			t = &storySong{ListeningTrack: p.ListeningTrack}
			songs[p.TrackID] = t
		}
		if p.skip && t.completed == 0 && t.Count == 0 {
			t.skips++
		}
		if !p.qualified {
			continue
		}
		r.Plays++
		d := p.at.Format(time.DateOnly)
		r.Hours[p.at.Hour()]++
		if p.Artist != "" {
			artists[p.Artist] = true
		}
		if t.Count == 0 {
			ordered = append(ordered, t)
			if r.Plays == 1 {
				r.First = &t.ListeningTrack
				r.FirstAt = p.at.Format("2006-01-02 15:04")
			}
			t.discovered = p.radio && !p.liked.Before(p.at)
			t.liked = !p.liked.IsZero()
		}
		t.Count++
		if !p.completed.IsZero() {
			if t.completed == 0 && t.skips > 0 && !p.completed.Before(p.at) && p.liked.After(p.completed) {
				t.changed = true
				t.prior = t.skips
			}
			t.completed++
		}
		if t.last != d {
			t.days++
			t.last = d
		}
		if days[d] == nil {
			days[d] = &storyGroup{}
			r.Days = append(r.Days, d)
			if last.AddDate(0, 0, 1).Format(time.DateOnly) == d {
				streak++
			} else {
				streak = 1
			}
			if streak > r.Streak {
				r.Streak = streak
				r.StreakEnd = d
			}
			last = p.at
		}
		days[d].add(p)
		m := p.at.Month()
		if months[m] == nil {
			months[m] = map[string]*storyGroup{}
		}
		if p.Artist != "" {
			if months[m][p.Artist] == nil {
				months[m][p.Artist] = &storyGroup{}
			}
			months[m][p.Artist].add(p)
		}
		if p.album != "" && p.credit != "" {
			k := albumKey{p.credit, p.album}
			if albums[k] == nil {
				albums[k] = &storyGroup{}
			}
			albums[k].add(p)
		}
		if p.bpm > 0 && p.bpm < 400 {
			tempos = append(tempos, p.bpm)
		}
		if p.mode == "minor" || p.mode == "major" {
			modes++
			if p.mode == "minor" {
				minor++
			}
		}
		if p.genres != "" {
			tagged++
			seen := map[string]bool{}
			for _, name := range strings.Split(p.genres, " · ") {
				g := genreName(name)
				if g != "" && !seen[g] {
					genres[g]++
					seen[g] = true
				}
			}
		}
	}
	if r.Plays == 0 {
		return nil
	}
	r.Tracks = len(ordered)
	r.Artists = len(artists)
	for _, t := range ordered {
		if t.Count == 1 {
			r.Singles++
		}
		if t.days >= 3 && t.days > r.Visits {
			r.Visits = t.days
			r.Companion = &t.ListeningTrack
		}
		if t.changed && t.prior > r.Skips {
			r.Skips = t.prior
			r.SecondChance = &t.ListeningTrack
		}
		if t.discovered {
			r.Discoveries++
			if len(r.Radio) < 6 {
				r.Radio = append(r.Radio, t.ListeningTrack)
			}
		}
	}
	var best *storyGroup
	for _, d := range r.Days {
		g := days[d]
		if best == nil || g.seconds > best.seconds {
			best = g
			r.BestDay = d
			r.DaySeconds = int(g.seconds)
			r.DayPlays = g.count
			r.DayTrack = &songs[g.leader].ListeningTrack
		}
	}
	best = nil
	for k, g := range albums {
		if len(g.tracks) < 2 {
			continue
		}
		if g.betterAlbum(best) {
			best = g
			r.Album = k.title
			r.AlbumArtist = k.artist
			r.AlbumPlays = g.count
			r.AlbumTracks = len(g.tracks)
			r.AlbumTrack = &songs[g.leader].ListeningTrack
		}
	}
	for m, groups := range months {
		var winner string
		for artist, g := range groups {
			if winner == "" || g.count > groups[winner].count || g.count == groups[winner].count && artist < winner {
				winner = artist
			}
		}
		if g := groups[winner]; g != nil {
			r.Months = append(r.Months, RecapMonth{m, g.count, songs[g.leader].ListeningTrack})
		}
	}
	if len(tempos) >= max(5, r.Plays/2) {
		sort.Float64s(tempos)
		n := len(tempos)
		r.Tempo = int(math.Round((tempos[n/2] + tempos[(n-1)/2]) / 2))
	}
	if modes >= max(5, r.Plays/2) {
		v := int(math.Round(100 * float64(minor) / float64(modes)))
		r.MinorPercent = &v
	}
	if tagged >= max(5, r.Plays/3) {
		r.GenreCount = len(genres)
		for g := range genres {
			r.Genres = append(r.Genres, g)
		}
		sort.Slice(r.Genres, func(i, j int) bool {
			a, b := r.Genres[i], r.Genres[j]
			if genres[a] == genres[b] {
				return a < b
			}
			return genres[a] > genres[b]
		})
		r.Genres = r.Genres[:min(3, len(r.Genres))]
	}
	if vector != nil {
		r.soundProfile(ordered, vector)
	}
	return r
}

// Compare each unique track to the rest of the library heard this year.
// A frequently repeated song should not pull its own reference point closer.
func (r *RecapStory) soundProfile(songs []*storySong, vector func(int64) []float32) {
	var center []float64
	type point struct {
		song  *storySong
		v     []float32
		score float64
	}
	var points []point
	for _, song := range songs {
		v := vector(song.TrackID)
		if len(v) == 0 {
			continue
		}
		if center == nil {
			center = make([]float64, len(v))
		}
		if len(v) != len(center) {
			continue
		}
		// The shared CLAP index contains unit vectors.
		for j, x := range v {
			center[j] += float64(x)
		}
		points = append(points, point{song: song, v: v})
	}
	if len(points) < 10 {
		return
	}
	var total, squares float64
	for i, p := range points {
		var dot, norm float64
		for j, x := range p.v {
			rest := center[j] - float64(x)
			dot += rest * float64(x)
			norm += rest * rest
		}
		if norm == 0 {
			return
		}
		score := dot / math.Sqrt(norm)
		points[i].score = score
		total += score
		squares += score * score
	}
	mean := total / float64(len(points))
	spread := math.Sqrt(max(0, squares/float64(len(points))-mean*mean))
	sort.SliceStable(points, func(i, j int) bool { return points[i].score < points[j].score })
	r.Typical = &points[len(points)-1].song.ListeningTrack
	// Only a clear outlier in the bottom decile with positive feedback qualifies.
	for _, p := range points[:len(points)/10] {
		t := p.song
		if mean-p.score >= max(.05, 1.5*spread) && (t.liked || t.completed >= 3 && t.days >= 2) && !t.changed {
			r.Surprise = &t.ListeningTrack
			break
		}
	}
}
