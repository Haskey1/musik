package playback

import (
	"maps"
	"math"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/queue"
)

// Only personal radio consumes these signals. Explicit stations and fixed
// lists contribute observations but their order and selection are untouched.
type radioPlan struct {
	songs, artists map[int64]bool
	mood           sessionMood
	rotate         bool
}

type sessionMood struct {
	energy, strength, offset float64
	sound                    []float32
}

func (m sessionMood) label() string {
	if m.strength < .025 || math.Abs(m.energy) < .18 {
		return ""
	}
	if m.energy > 0 {
		return "energy"
	}
	return "calm"
}

func (m sessionMood) boost(meta index.Meta, vector []float32) float64 {
	if m.strength == 0 {
		return 0
	}
	energy := queue.MoodPresetScore(meta, "energy")
	// Use similarity relative to a neutral match. Dissimilar preferences
	// cancel rather than forcing the listener into a categorical preset.
	sound := math.Min(1, math.Max(-1, (float64(dot32(m.sound, vector))-m.offset)*3))
	return m.strength * (.65*m.energy*energy + .35*sound)
}

func listenWeight(v db.RadioListen) float64 {
	if v.Outcome == "early_skip" {
		if v.Seconds >= 0 && v.Seconds < 10 {
			return -.7
		}
		return -.5
	}
	weight := .4
	switch v.Intent {
	case "choice", "repeat":
		weight = 1
	case "jump":
		weight = .85
	case "seed":
		weight = .8
	case "boosted":
		weight = .2 // Don't amplify the algorithm's own predictions.
	}
	if v.Outcome != "finished" {
		if v.Ratio < .6 {
			return 0
		}
		weight *= .5
	}
	if v.Liked {
		weight += .15
	}
	return weight
}

func buildMood(idx *index.Index, history []db.RadioListen, now, reset time.Time) sessionMood {
	var m sessionMood
	var mass, fresh, signed float64
	n, choices := 0, 0
	active, positive := false, false
	seen := map[int64]bool{}
	for _, v := range history {
		age := now.Sub(v.At)
		if age >= 2*time.Hour || !v.At.After(reset) || n == 12 {
			break
		}
		if age < 0 || seen[v.TrackID] {
			continue
		}
		row, ok := idx.RowOf(v.TrackID)
		if !ok {
			continue
		}
		w := listenWeight(v)
		if w == 0 {
			continue
		}
		for _, id := range idx.CloneIDs(v.TrackID) {
			seen[id] = true
		}
		meta := idx.MetaAt(row)
		vec := idx.Vector(row)
		if len(m.sound) == 0 {
			m.sound = make([]float32, len(vec))
		}
		if len(vec) != len(m.sound) {
			continue
		}
		n++
		if v.Outcome == "early_skip" {
			active = true
		}
		positive = positive || w > 0
		if w > 0 && (v.Intent == "choice" || v.Intent == "jump" || v.Intent == "seed" || v.Intent == "repeat") {
			choices++
		}
		mass += math.Abs(w)
		w *= 1 - float64(age)/float64(2*time.Hour)
		fresh += math.Abs(w)
		signed += w
		m.energy += w * queue.MoodPresetScore(meta, "energy")
		for j, value := range vec {
			m.sound[j] += float32(w) * value
		}
	}
	// Skips alone identify what to avoid, not what the listener wants next.
	if n < 3 || fresh == 0 || !positive {
		return sessionMood{}
	}
	limit := .10
	if choices >= 3 {
		limit = .30
	} else if choices > 0 || active {
		limit = .25
	}
	// Divide confidence by the original mass, so a group of equally old
	// observations fades too. Replaying a single song never supplies a quorum.
	m.strength = limit * min(1, float64(n-2)/3) * fresh / max(1, mass)
	m.energy /= fresh
	m.offset = .65 * signed / fresh
	for j := range m.sound {
		m.sound[j] /= float32(fresh)
	}
	return m
}

type songHistory struct {
	last            db.RadioListen
	skips, finishes int
	streakEnded     bool
}

func (s songHistory) rest() time.Duration {
	const day = 24 * time.Hour
	switch {
	case s.skips >= 3:
		return 30 * day
	case s.skips == 2:
		return 14 * day
	case s.skips == 1:
		return 9 * day
	case s.last.Outcome == "finished" && (s.last.Intent == "choice" || s.last.Intent == "repeat"):
		return 3 * day
	case s.last.Outcome == "finished" && s.finishes >= 2:
		return 4 * day
	default:
		return 7 * day
	}
}

type artistHistory struct {
	count   int
	recent  bool
	skips   map[int64]bool
	last    time.Time
	stopped bool
}

func (a *artistHistory) observe(v db.RadioListen, position int) {
	if position < 7 {
		a.recent = true
	}
	if position < 30 {
		a.count++
	}
	if a.stopped || v.Outcome == "" {
		return
	}
	if v.Outcome != "early_skip" {
		a.stopped = true
		return
	}
	if a.skips == nil {
		a.skips = map[int64]bool{}
		a.last = v.At
	}
	a.skips[v.TrackID] = true
}

func (a *artistHistory) resting(now time.Time) bool {
	age := now.Sub(a.last)
	return a.recent || a.count >= 3 || (len(a.skips) >= 3 && age < 6*time.Hour) || (len(a.skips) >= 2 && age < 2*time.Hour)
}

func buildRotation(idx *index.Index, history []db.RadioListen, now time.Time, current int64) (map[int64]bool, map[int64]bool) {
	// The latest occurrence represents all copies of the song. A manual
	// replay of one file must also break a skip streak on another copy.
	representative := map[int64]int64{}
	bySong := map[int64]songHistory{}
	byArtist := map[string]*artistHistory{}
	record := func(v db.RadioListen, pos int) {
		row, ok := idx.RowOf(v.TrackID)
		if !ok {
			return
		}
		meta := idx.MetaAt(row)
		names := meta.Artists
		if len(names) == 0 {
			names = []string{meta.Artist}
		}
		for _, name := range names {
			k := index.ArtistKey(name)
			if k == "" {
				continue
			}
			a := byArtist[k]
			if a == nil {
				a = &artistHistory{}
				byArtist[k] = a
			}
			obs := v
			if id, ok := representative[v.TrackID]; ok {
				obs.TrackID = id
			}
			a.observe(obs, pos)
		}
	}
	offset := 0
	if current != 0 && (len(history) == 0 || history[0].TrackID != current) {
		record(db.RadioListen{TrackID: current}, 0)
		offset = 1
	}
	for pos, v := range history {
		age := now.Sub(v.At)
		id, known := representative[v.TrackID]
		if !known {
			if age >= 30*24*time.Hour {
				continue
			}
			id = v.TrackID
			for _, clone := range idx.CloneIDs(id) {
				representative[clone] = id
			}
		}
		if (pos+offset < 30 && age < 30*24*time.Hour) || age < 6*time.Hour {
			record(v, pos+offset)
		}
		s := bySong[id]
		if s.last.TrackID == 0 {
			s.last = v
		}
		if v.Outcome == "finished" && age < 30*24*time.Hour {
			s.finishes++
		}
		if v.Outcome != "early_skip" {
			s.streakEnded = true
		} else if !s.streakEnded {
			s.skips++
		}
		bySong[id] = s
	}
	songs, artists := map[int64]bool{}, map[int64]bool{}
	for clone, id := range representative {
		s := bySong[id]
		if now.Sub(s.last.At) < s.rest() {
			songs[clone] = true
		}
	}
	for k, a := range byArtist {
		if a.resting(now) {
			for _, row := range idx.RowsForArtist(k) {
				artists[idx.MetaAt(row).ID] = true
			}
		}
	}
	return songs, artists
}

// Use the same profile snapshot for the opening song and its first queue.
// Reload it on every subsequent refill, including after a settings change.
type radioInput struct {
	prefs   db.RadioPrefs
	now     time.Time
	history []db.RadioListen
}

func (e *Engine) radioInput(sess *Session) radioInput {
	input := radioInput{prefs: e.radioPrefs(), now: time.Now()}
	if !sess.PersonalRadio() || (!input.prefs.AutoMood && !input.prefs.AdaptiveRotation) {
		return input
	}
	history, err := e.Store.RadioListens(input.now, input.prefs.AdaptiveRotation)
	if err != nil {
		e.observe("radio_history_error", 0)
		return input
	}
	input.history = history
	return input
}

func (input radioInput) plan(idx *index.Index, sess *Session, current int64) radioPlan {
	var p radioPlan
	if !sess.PersonalRadio() {
		return p
	}
	if input.prefs.AutoMood && len(sess.Personal.Avoid) == 0 {
		p.mood = buildMood(idx, input.history, input.now, input.prefs.MoodResetAt)
	}
	if input.prefs.AdaptiveRotation {
		p.rotate = true
		p.songs, p.artists = buildRotation(idx, input.history, input.now, current)
	}
	return p
}

// ClearMoodLabels hides out-of-date hints without replacing any queued
// impressions. Each engine owns just the sessions of its profile.
func (e *Engine) ClearMoodLabels() {
	e.sessionsMu.RLock()
	sessions := make([]*Session, 0, len(e.sessions))
	for _, s := range e.sessions {
		sessions = append(sessions, s)
	}
	e.sessionsMu.RUnlock()
	for _, s := range sessions {
		s.Lock()
		s.MoodLabel = ""
		s.Unlock()
	}
}

// Apply the short artist rest first, then relax it before song rests. These
// are transient filters. Never clear a session's history, rules or anchor.
func (p radioPlan) filters(base map[int64]bool) []map[int64]bool {
	if !p.rotate {
		return []map[int64]bool{base}
	}
	songs := maps.Clone(base)
	if songs == nil {
		songs = map[int64]bool{}
	}
	maps.Copy(songs, p.songs)
	all := maps.Clone(songs)
	maps.Copy(all, p.artists)
	out := []map[int64]bool{all}
	if len(all) > len(songs) {
		out = append(out, songs)
	}
	if len(songs) > len(base) {
		out = append(out, base)
	}
	return out
}
