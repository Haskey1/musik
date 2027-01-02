package playback

import (
	"math"
	"slices"

	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/rules"
)

const (
	radioCloseSound  = 0.80
	radioInterestFit = 0.72
	radioShiftSize   = 5
)

type personalRadioState struct {
	LastEarlySkip int64       `json:"last_early_skip,omitempty"`
	Remaining     int         `json:"remaining,omitempty"`
	Prefer        [][]float32 `json:"prefer,omitempty"`
	Avoid         [][]float32 `json:"avoid,omitempty"`
}

func (s *Session) PersonalRadio() bool {
	return s.Mode == "radio" && s.Anchor.Kind == "" && s.MoodPreset == "" &&
		len(s.ActiveContextIDs) == 0 && len(s.DailyIDs) == 0 && !s.OtherRadioStation
}

func (e *Engine) trackVector(id int64) []float32 {
	if row, ok := e.Idx.RowOf(id); ok {
		return e.Idx.Vector(row)
	}
	return nil
}

func (e *Engine) radioInterests() [][]float32 {
	const maxDirections = 6
	dim := e.Idx.Dim()
	directions := make([][]float32, 0, maxDirections)
	add := func(vector []float32) {
		if len(directions) < maxDirections && len(vector) == dim && dim > 0 &&
			dot32(vector, vector) > 0 && maxSimilarity(vector, directions) < 0.88 {
			directions = append(directions, vector)
		}
	}
	for _, centroid := range e.tasteCentroidVecs() {
		add(centroid)
	}
	ids, _ := e.Store.RadioInterestTracks()
	for _, id := range ids {
		if len(directions) == maxDirections {
			break
		}
		add(e.trackVector(id))
	}
	add(e.Taste.Get())
	return directions
}

func maxSimilarity(vector []float32, references [][]float32) float32 {
	var best float32
	for _, reference := range references {
		best = max(best, dot32(vector, reference))
	}
	return best
}

// personalRadioEnd runs only for accepted closes of the current play. A
// completion or late skip breaks the streak, but leaves an active window intact.
func (e *Engine) personalRadioEnd(sess *Session, ev Event, outcome string) string {
	state := &sess.Personal
	previous := state.LastEarlySkip
	state.LastEarlySkip = 0
	if ev.Reason != "mood_shift" && outcome == "early_skip" {
		current := e.trackVector(ev.TrackID)
		if len(current) > 0 {
			state.LastEarlySkip = ev.TrackID
			before := e.trackVector(previous)
			if previous != ev.TrackID && dot32(current, before) >= radioCloseSound {
				state.LastEarlySkip = 0
				state.Prefer = e.radioInterests()
				state.Avoid = [][]float32{before, current}
				state.Remaining = radioShiftSize
				return "skip_direction"
			}
		}
	}
	if state.Remaining > 0 {
		state.Remaining--
		if state.Remaining == 0 {
			state.Prefer, state.Avoid = nil, nil
			return "direction_window_end"
		}
	}
	return ""
}

// During a short window, retrieve from familiar territory. Keep the ordinary
// queue available as a fallback when catalog exclusions exhaust that territory.
func (e *Engine) directionExclusions(sess *Session, eval *rules.Evaluator) map[int64]bool {
	state := sess.Personal
	if !sess.PersonalRadio() || state.Remaining == 0 || len(state.Prefer) == 0 {
		return nil
	}
	queries := append(slices.Clone(state.Prefer), state.Avoid...)
	for _, query := range queries {
		if len(query) != e.Idx.Dim() {
			return nil
		}
	}
	sims := e.Idx.FusedSimsTo(queries...)
	preferred, avoided := sims[:len(state.Prefer)], sims[len(state.Prefer):]
	var familiar, clearlyDifferent []int64
	for row, n := 0, e.Idx.Size(); row < n; row++ {
		id := e.Idx.MetaAt(row).ID
		if sess.Exclude[id] || (eval != nil && eval.HardBlocked(id)) {
			continue
		}
		similarity := maxRowSimilarity(row, avoided)
		if maxRowSimilarity(row, preferred) >= radioInterestFit && similarity < radioCloseSound {
			familiar = append(familiar, id)
			if similarity < radioInterestFit {
				clearlyDifferent = append(clearlyDifferent, id)
			}
		}
	}
	if len(clearlyDifferent) > 0 {
		familiar = clearlyDifferent
	}
	if len(familiar) == 0 {
		return nil
	}
	exclude := make(map[int64]bool, max(0, e.Idx.Size()-len(familiar)))
	for row, n := 0, e.Idx.Size(); row < n; row++ {
		exclude[e.Idx.MetaAt(row).ID] = true
	}
	for _, id := range familiar {
		delete(exclude, id)
	}
	return exclude
}

func maxRowSimilarity(row int, similarities [][]float32) float32 {
	var best float32
	for _, scores := range similarities {
		if row < len(scores) {
			best = max(best, scores[row])
		}
	}
	return best
}

func (e *Engine) pickPersonalRadioOpening(sess *Session, exclude map[int64]bool, mood sessionMood) int64 {
	history, err := e.Store.RecentRadioOpenings()
	if err != nil || len(history) == 0 {
		return 0
	}
	var openings [][][]float32
	lastSession := ""
	for _, play := range history {
		if play.SessionID != lastSession {
			openings = append(openings, nil)
			lastSession = play.SessionID
		}
		if vector := e.trackVector(play.TrackID); len(vector) > 0 {
			openings[len(openings)-1] = append(openings[len(openings)-1], vector)
		}
	}
	openings = slices.DeleteFunc(openings, func(vectors [][]float32) bool { return len(vectors) == 0 })
	directions := e.radioInterests()
	if len(directions) == 0 || len(openings) == 0 {
		return 0
	}
	queries := slices.Clone(directions)
	for _, opening := range openings {
		queries = append(queries, opening...)
	}
	sims := e.Idx.FusedSimsTo(queries...)
	interestSims, historySims := sims[:len(directions)], sims[len(directions):]
	openingSims := make([][][]float32, 0, len(openings))
	for _, opening := range openings {
		openingSims = append(openingSims, historySims[:len(opening)])
		historySims = historySims[len(opening):]
	}

	type option struct {
		id    int64
		score float64
	}
	byDirection := make([]map[string]option, len(directions))
	for i := range byDirection {
		byDirection[i] = make(map[string]option)
	}
	eval := e.sessionRules(sess)
	for row, n := 0, len(interestSims[0]); row < n; row++ {
		meta := e.Idx.MetaAt(row)
		if exclude[meta.ID] || (eval != nil && eval.HardBlocked(meta.ID)) {
			continue
		}
		fit, direction := float32(0), 0
		for i, scores := range interestSims {
			if sim := scores[row]; sim > fit {
				fit, direction = sim, i
			}
		}
		if fit < radioInterestFit {
			continue
		}
		var repeated float64
		for _, opening := range openingSims {
			repeated += max(0, float64(maxRowSimilarity(row, opening)-radioInterestFit)) / (1 - radioInterestFit)
		}
		score := float64(fit) + mood.boost(meta, e.Idx.Vector(row)) - 0.65*repeated/float64(len(openings))
		if eval != nil {
			score -= 0.35 * eval.Downrank(meta.ID)
		}
		artist := index.ArtistKey(meta.Artist)
		if artist == "" {
			artist = index.TrackKey(meta.ID)
		}
		group := byDirection[direction]
		if existing := group[artist]; existing.id == 0 || existing.score < score {
			group[artist] = option{meta.ID, score}
		}
	}

	// Each direction gets the weight of its best candidate. Within it each
	// artist contributes at most one candidate regardless of discography size.
	rng := e.Builder.ForkRNG()
	var chosen option
	var directionWeight float64
	for _, group := range byDirection {
		var picked option
		var sum, best float64
		for _, candidate := range group {
			weight := math.Exp(candidate.score / 0.07)
			sum += weight
			best = max(best, weight)
			if rng.Float64()*sum < weight {
				picked = candidate
			}
		}
		directionWeight += best
		if best > 0 && rng.Float64()*directionWeight < best {
			chosen = picked
		}
	}
	if chosen.id != 0 {
		sess.Personal = personalRadioState{
			Remaining: db.RadioOpeningSize,
			Prefer:    [][]float32{e.trackVector(chosen.id)},
		}
	}
	return chosen.id
}
