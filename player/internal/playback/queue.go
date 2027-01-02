package playback

import (
	"encoding/json"
	"log"
	"math"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
	"github.com/torwin-job/musik/player/internal/queue"
	"github.com/torwin-job/musik/player/internal/rules"
	"github.com/torwin-job/musik/player/internal/taste"
)

func (e *Engine) ExcludeTrack(sess *Session, trackID int64) {
	if trackID == 0 || sess == nil {
		return
	}
	if sess.Exclude == nil {
		sess.Exclude = map[int64]bool{}
	}
	for _, id := range e.Idx.CloneIDs(trackID) {
		sess.Exclude[id] = true
	}
}

// dropFromQueue removes a track (and its clones) from the upcoming radio queue: once it
// has started or ended it must not come back as "next". The phone may play a different
// track than the server's queue[0] (it plays its own prefetched copy of the queue ahead
// of the server's answer), so the queue can still hold the track the phone is on.
func (e *Engine) dropFromQueue(sess *Session, trackID int64) {
	if sess == nil || trackID == 0 || len(sess.Queue) == 0 {
		return
	}
	drop := map[int64]bool{}
	for _, id := range e.Idx.CloneIDs(trackID) {
		drop[id] = true
	}
	drop[trackID] = true
	kept := sess.Queue[:0:0]
	for _, item := range sess.Queue {
		if !drop[item.TrackID] {
			kept = append(kept, item)
		}
	}
	if len(kept) != len(sess.Queue) {
		sess.Queue = kept
	}
}

func (e *Engine) SeedRadioExclude(sess *Session) {
	ids, err := e.Store.RecentTrackIDs(48, max(120, e.Idx.Size()))
	if err != nil {
		return
	}
	for _, id := range ids {
		e.ExcludeTrack(sess, id)
	}
}

func (e *Engine) PickStart(sess *Session, seed *int64) int64 {
	e.excludeRuleTargets(sess)
	var startID int64
	if seed != nil {
		startID = *seed
	} else if e.Discovering() && sess.MoodPreset == "" {
		startID = e.Builder.PickRandom(sess.Exclude)
	} else {
		startID = e.pickTasteStart(sess)
	}
	if _, ok := e.Idx.RowOf(startID); ok {
		return startID
	}
	return e.pickRandomOrRelax(sess)
}

// pickRandomOrRelax picks outside exclude. When exclude covers the catalog,
// it drops the soft exclude, keeps hard rule blocks, and logs that choice.
// It returns 0 when nothing playable remains, which stops the radio.
func (e *Engine) pickRandomOrRelax(sess *Session) int64 {
	if sess.Exclude == nil {
		sess.Exclude = map[int64]bool{}
	}
	if id := e.Builder.PickRandom(sess.Exclude); id != 0 {
		return id
	}
	if e.Idx.Size() == 0 || len(sess.Exclude) == 0 {
		return 0
	}
	log.Printf("radio: exclude covers catalog session=%s mode=%s excluded=%d catalog=%d; relaxing exclude",
		sess.ID, sess.Mode, len(sess.Exclude), e.Idx.Size())
	sess.Exclude = map[int64]bool{}
	e.excludeRuleTargets(sess)
	id := e.Builder.PickRandom(sess.Exclude)
	if id == 0 {
		log.Printf("radio: no playable track after relaxing exclude session=%s mode=%s; stopping",
			sess.ID, sess.Mode)
	}
	return id
}

func (e *Engine) pickTasteStart(sess *Session) int64 {
	return e.pickTunedStart(sess, sess.Exclude, sessionMood{})
}

func (e *Engine) pickTunedStart(sess *Session, exclude map[int64]bool, mood sessionMood) int64 {
	n := e.Idx.Size()
	if n == 0 {
		return 0
	}
	recent := map[int64]bool{}
	if ids, err := e.Store.RecentTrackIDs(48, max(120, n)); err == nil {
		for _, id := range ids {
			for _, cloneID := range e.Idx.CloneIDs(id) {
				recent[cloneID] = true
			}
		}
	}
	for id := range exclude {
		recent[id] = true
	}

	type pair struct {
		row int
		sim float32
	}
	if sess.MoodPreset == "" && e.Builder.RandomFloat64() < 0.12 && n > 8 {
		if id := e.Builder.PickRandom(recent); id != 0 {
			return id
		}
	}

	k := 20
	if sess.MoodPreset != "" {
		k = 80
	}
	top := e.Idx.TopK(e.tasteForQueue(sess), k, recent)
	if len(top) == 0 {
		return e.Builder.PickRandom(recent)
	}
	candidates := make([]pair, 0, len(top))
	for _, p := range top {
		meta := e.Idx.MetaAt(p.Row)
		sim := p.Score + float32(0.75*queue.MoodPresetScore(meta, sess.MoodPreset))
		if mood.strength > 0 {
			sim += float32(mood.boost(meta, e.Idx.Vector(p.Row)))
		}
		candidates = append(candidates, pair{p.Row, sim})
	}

	const temp = 0.08
	weights := make([]float64, len(candidates))
	var sum float64
	maxSim := candidates[0].sim
	for _, p := range candidates {
		if p.sim > maxSim {
			maxSim = p.sim
		}
	}
	for i, p := range candidates {
		w := math.Exp(float64(p.sim-maxSim) / temp)
		weights[i] = w
		sum += w
	}
	if sum <= 0 {
		return e.Idx.MetaAt(candidates[0].row).ID
	}
	r := e.Builder.RandomFloat64() * sum
	for i, w := range weights {
		r -= w
		if r <= 0 {
			return e.Idx.MetaAt(candidates[i].row).ID
		}
	}
	return e.Idx.MetaAt(candidates[len(candidates)-1].row).ID
}

func (e *Engine) tasteForQueue(sess *Session) []float32 {
	dp := db.DayPart(time.Now().Hour())
	var base []float32
	if e.TasteState != nil {
		if sess == nil {
			return e.TasteState.Effective(dp, nil, taste.DefaultDaypartMinimum)
		}
		base = e.TasteState.Effective(dp, &sess.TasteState, taste.DefaultDaypartMinimum)
		base = taste.BlendContexts(base, e.contextBlends(sess.ActiveContextIDs))
	} else if e.Taste != nil {
		base = e.Taste.Get()
	}
	if sess == nil || sess.Anchor.Kind == "" {
		return base
	}
	return blendAnchor(base, e.anchorVector(sess), anchorWeight(sess.Anchor.Proximity))
}

func (e *Engine) transitionsFrom(currentID int64) map[int64]float64 {
	e.transMu.RLock()
	defer e.transMu.RUnlock()
	if e.transitions == nil {
		return nil
	}
	src := e.transitions[currentID]
	if len(src) == 0 {
		return nil
	}
	out := make(map[int64]float64, len(src))
	for k, v := range src {
		out[k] = v
	}
	return out
}

// HideBlocked drops hard-blocked tracks from live radio and generated mixes.
func (e *Engine) HideBlocked() {
	e.sessionsMu.RLock()
	list := make([]*Session, 0, len(e.sessions))
	for _, sess := range e.sessions {
		list = append(list, sess)
	}
	e.sessionsMu.RUnlock()
	for _, sess := range list {
		sess.Lock()
		e.dropBlockedLocked(sess)
		sess.Unlock()
	}
}

func (e *Engine) dropBlockedLocked(sess *Session) {
	if sess == nil {
		return
	}
	eval := e.sessionRules(sess)
	if eval == nil {
		return
	}
	switch sess.Mode {
	case "radio", "session", "share":
		e.dropBlockedRadioLocked(sess, eval)
	default:
		if GeneratedMixKind(sess.PlaylistKind) && len(sess.DailyIDs) > 0 {
			e.dropBlockedFixedLocked(sess, eval)
		}
	}
}

func (e *Engine) dropBlockedRadioLocked(sess *Session, eval *rules.Evaluator) {
	blockedNow := eval.HardBlocked(sess.Current)
	e.RefreshQueue(sess, sess.Current, "block")
	if !blockedNow {
		return
	}
	if len(sess.Queue) == 0 {
		sess.Current = 0
		sess.CurrentItem = queue.Item{}
		e.persistLocked(sess)
		return
	}
	next := sess.Queue[0]
	sess.Queue = append([]queue.Item(nil), sess.Queue[1:]...)
	sess.Prev = sess.Current
	sess.Current = next.TrackID
	sess.CurrentItem = next
	e.ExcludeTrack(sess, next.TrackID)
	e.createCurrentImpression(sess, "block", "block")
	e.persistLocked(sess)
	e.warm(sess)
}

func (e *Engine) dropBlockedFixedLocked(sess *Session, eval *rules.Evaluator) {
	filtered := eval.FilterIDs(sess.DailyIDs)
	if len(filtered) == len(sess.DailyIDs) {
		return
	}
	cur := sess.Current
	sess.DailyIDs = filtered
	if len(filtered) == 0 {
		sess.DailyPos = 0
		sess.Current = 0
		sess.CurrentItem = queue.Item{}
		sess.Queue = nil
		e.persistLocked(sess)
		return
	}
	pos := 0
	found := false
	for i, id := range filtered {
		if id == cur {
			pos = i
			found = true
			break
		}
	}
	if !found {
		if sess.DailyPos >= len(filtered) {
			pos = len(filtered) - 1
		} else if sess.DailyPos > 0 {
			pos = sess.DailyPos
			if pos >= len(filtered) {
				pos = len(filtered) - 1
			}
		}
		sess.Current = filtered[pos]
		sess.CurrentItem = queue.Item{}
	}
	sess.DailyPos = pos
	e.RebuildFixedQueue(sess)
}

func (e *Engine) RefreshQueue(sess *Session, currentID int64, reason string) {
	e.refreshQueue(sess, currentID, reason, e.radioInput(sess))
}

func (e *Engine) refreshQueue(sess *Session, currentID int64, reason string, input radioInput) {
	started := input.now
	defer func() { e.observe("queue_build", time.Since(started)) }()
	previous := append([]queue.Item(nil), sess.Queue...)
	e.excludeRuleTargets(sess)
	size := e.Cfg.QueueSize
	if size < 1 {
		size = 6
	}
	if sess.PersonalRadio() && sess.Personal.Remaining > 0 {
		limit := sess.Personal.Remaining - 1
		if reason == "skip_direction" {
			limit++
		}
		size = min(size, limit)
	}
	dp := db.DayPart(time.Now().Hour())
	prefs := input.prefs
	decision := queue.DecideExplore(queue.ExploreInput{
		Arms: e.exploreArms(), Counts: e.exploreCounts(), Size: size,
		Lo: prefs.ExploreLo, Hi: prefs.ExploreHi, Discover: e.Discovering(),
		Now: time.Now().UTC(), Rng: e.Builder.ForkRNG(),
	})
	model := e.Ranker
	tasteVec := e.tasteForQueue(sess)
	eval := e.sessionRules(sess)
	opts := queue.CoreOpts{
		CurrentID: currentID, Taste: tasteVec,
		Session: sess.TasteState.Positive.Vector, Daypart: e.daypartVector(dp),
		Centroids: e.centroidsForQueue(sess, tasteVec), Contexts: e.contextBlends(sess.ActiveContextIDs),
		Exclude: sess.Exclude, Rules: eval,
		Transitions: e.transitionsFrom(currentID),
		Profile:     queue.TransitionProfile(sess.TransitionProfile),
		Size:        size, Model: &model,
		Negative: func(vector []float32) float64 {
			penalty := e.TasteState.NegativePenalty(vector, &sess.TasteState)
			if sess.PersonalRadio() && sess.Personal.Remaining > 0 {
				penalty += float64(max(0, maxSimilarity(vector, sess.Personal.Avoid)-radioInterestFit))
			}
			return penalty
		},
		DaypartName: dp, ContextIDs: sess.ActiveContextIDs,
		Discover: e.Discovering(), Allocation: &decision,
		MoodPreset:        sess.MoodPreset,
		LearnedTransition: e.learnedTransition(),
	}
	plan := input.plan(e.Idx, sess, currentID)
	sess.MoodLabel = plan.mood.label()
	if plan.mood.strength > 0 {
		opts.MoodAdjustment = plan.mood.boost
	}
	if plan.rotate {
		opts.DistinctArtists = true
	}
	build := func(base map[int64]bool) []queue.Item {
		for _, filter := range plan.filters(base) {
			opts.Exclude = filter
			if items := e.Builder.BuildCore(opts); len(items) > 0 {
				return items
			}
		}
		return nil
	}
	var built []queue.Item
	if size > 0 {
		if preferred := e.directionExclusions(sess, eval); preferred != nil {
			built = build(preferred)
		}
		if len(built) == 0 {
			built = build(sess.Exclude)
		}
	}
	if reason != "" && sess.Mode != "share" {
		requestID := db.NewID()
		previousByTrack := make(map[int64]queue.Item, len(previous))
		for _, item := range previous {
			if item.ImpressionID != "" {
				previousByTrack[item.TrackID] = item
			}
		}
		kept := map[string]bool{}
		newImpressions := make([]db.RecommendationImpression, 0, len(built))
		for position := range built {
			item := &built[position]
			if existing, ok := previousByTrack[item.TrackID]; ok {
				item.ImpressionID = existing.ImpressionID
				item.RequestID = existing.RequestID
				item.Source = existing.Source
				item.FeaturesJSON = existing.FeaturesJSON
				item.Intent = existing.Intent
				kept[existing.ImpressionID] = true
				continue
			}
			item.ImpressionID = db.NewID()
			item.RequestID = requestID
			newImpressions = append(newImpressions, db.RecommendationImpression{
				ImpressionID: item.ImpressionID, RequestID: requestID,
				SessionID: sess.ID, TrackID: item.TrackID, Position: position,
				Score: item.Score, CosineTaste: item.CosineTaste,
				CosineCurrent: item.CosineCur, Explore: item.Explore,
				NewBoost: item.NewBoost, Maturity: e.Maturity(), Mode: sess.Mode,
				Source: item.Source, FeaturesJSON: item.FeaturesJSON,
			})
		}
		var superseded []string
		for _, item := range previous {
			if item.ImpressionID != "" && !kept[item.ImpressionID] {
				superseded = append(superseded, item.ImpressionID)
			}
		}
		policy, _ := json.Marshal(map[string]any{
			"schema_version":    queue.PolicySchemaVersion,
			"explore_enabled":   decision.Enabled,
			"adaptive_rotation": plan.rotate,
			"mood_strength":     plan.mood.strength,
			"mood_direction":    sess.MoodLabel,
			"explore_share":     decision.ExploreShare,
			"sampled_p":         decision.SampledP,
			"source_p":          decision.SourceP,
			"allocation":        decision.SourceShare,
			"bounds":            []float64{decision.Bounds[0], decision.Bounds[1]},
			"reason":            decision.Reason,
		})
		_ = e.Store.CreateRecommendationRequest(db.RecommendationRequest{
			RequestID: requestID, SessionID: sess.ID, Reason: reason,
			PolicyVersion: "queue-core-v1", ModelVersion: model.ModelVersion,
			CandidateCount: e.Idx.Size(),
			LatencyMS:      float64(time.Since(started).Microseconds()) / 1000,
			PolicyJSON:     string(policy),
		}, newImpressions, superseded)
		_ = e.Store.AttachRequestContexts(requestID, sess.ActiveContextIDs)
	}
	sess.Queue = built
	sess.LastQueueAt = time.Now()
	sess.UpdatedAt = time.Now()
	e.persistLocked(sess)
	e.warm(sess)
}

func (e *Engine) createCurrentImpression(sess *Session, source, reason string) {
	if sess == nil || sess.Current == 0 || source == "" || sess.Mode == "share" {
		return
	}
	item, request, impression := e.currentImpression(sess, sess.Current, source, reason)
	if err := e.Store.CreateRecommendationRequest(request, []db.RecommendationImpression{impression}, nil); err == nil {
		sess.CurrentItem = item
	}
}

func (e *Engine) currentImpression(sess *Session, trackID int64, source, reason string) (queue.Item, db.RecommendationRequest, db.RecommendationImpression) {
	item := e.trackItem(trackID)
	item.ImpressionID, item.RequestID, item.Source = db.NewID(), db.NewID(), source
	item.FeaturesJSON = `{"schema_version":1,"start":true}`
	if reason == "radio_start" && sess.Mode == "radio" {
		item.FeaturesJSON = `{"schema_version":1,"start":true,"personal_radio":false}`
		if sess.PersonalRadio() {
			item.FeaturesJSON = `{"schema_version":1,"start":true,"personal_radio":true}`
		}
	}
	request := db.RecommendationRequest{
		RequestID: item.RequestID, SessionID: sess.ID, Reason: reason,
		PolicyVersion: "queue-core-v1", ModelVersion: e.Ranker.ModelVersion,
		CandidateCount: e.Idx.Size(),
	}
	impression := db.RecommendationImpression{
		ImpressionID: item.ImpressionID, RequestID: item.RequestID,
		SessionID: sess.ID, TrackID: trackID, Position: 0,
		Maturity: e.Maturity(), Mode: sess.Mode, Source: source,
		FeaturesJSON: item.FeaturesJSON,
	}
	return item, request, impression
}

func (e *Engine) RebuildFixedQueue(sess *Session) { e.rebuildFixedQueue(sess, "") }

func (e *Engine) rebuildFixedQueue(sess *Session, intent string) {
	if IsFixedMode(sess.Mode) && sess.Current != 0 && sess.CurrentItem.ImpressionID == "" {
		e.createCurrentImpression(sess, "manual", "playlist")
		sess.CurrentItem.Intent = intent
	}
	sess.Queue = nil
	limit := e.Cfg.QueueSize
	if IsFixedMode(sess.Mode) {
		limit = 50
	}
	for i := sess.DailyPos + 1; i < len(sess.DailyIDs) && len(sess.Queue) < limit; i++ {
		id := sess.DailyIDs[i]
		row, ok := e.Idx.RowOf(id)
		if !ok {
			continue
		}
		m := e.Idx.MetaAt(row)
		label := sess.PlaylistName
		if label == "" {
			label = "плейлист"
		}
		sess.Queue = append(sess.Queue, queue.Item{
			TrackID: m.ID, Artist: m.Artist, Title: m.Title, Album: m.Album,
			Path: m.Path, Duration: m.Duration, Explanation: label,
		})
	}
	e.persistLocked(sess)
	e.warm(sess)
}

func (e *Engine) Advance(sess *Session) int64 {
	nextID := int64(0)
	if len(sess.DailyIDs) > 0 {
		sess.DailyPos++
		if sess.DailyPos < len(sess.DailyIDs) {
			nextID = sess.DailyIDs[sess.DailyPos]
			if nextID != sess.Current {
				e.rememberBack(sess)
			}
			sess.Prev = sess.Current
			sess.Current = nextID
			sess.CurrentItem = queue.Item{}
			e.ExcludeTrack(sess, nextID)
			e.RebuildFixedQueue(sess)
			sess.UpdatedAt = time.Now()
			e.persistLocked(sess)
			e.warm(sess)
			return nextID
		}
		if IsFixedMode(sess.Mode) {
			sess.DailyPos = len(sess.DailyIDs) - 1
			sess.Queue = nil
			sess.UpdatedAt = time.Now()
			e.persistLocked(sess)
			return 0
		}
		sess.DailyIDs = nil
		sess.Mode = "radio"
	}
	// never hand out the track that is playing now as the next one
	e.dropFromQueue(sess, sess.Current)
	if len(sess.Queue) > 0 {
		sess.CurrentItem = sess.Queue[0]
		nextID = sess.CurrentItem.TrackID
		sess.Queue = sess.Queue[1:]
	} else if sess.Mode == "radio" || sess.Mode == "session" || sess.Mode == "share" {
		nextID = e.pickRandomOrRelax(sess)
	}
	if nextID != 0 && nextID != sess.Current {
		e.rememberBack(sess)
	}
	sess.Prev = sess.Current
	if nextID != 0 {
		sess.Current = nextID
		e.ExcludeTrack(sess, nextID)
		if sess.CurrentItem.TrackID != nextID {
			e.createCurrentImpression(sess, "refill", "refill")
		}
		if len(sess.Queue) < e.Cfg.QueueSize/2 ||
			(len(sess.Queue) == 0 && sess.PersonalRadio() && sess.Personal.Remaining > 0) {
			e.RefreshQueue(sess, nextID, "refill")
		} else {
			sess.UpdatedAt = time.Now()
			e.persistLocked(sess)
			e.warm(sess)
		}
	} else {
		sess.UpdatedAt = time.Now()
		e.persistLocked(sess)
	}
	return nextID
}

func (e *Engine) persistTaste(trackVec []float32, signed, alpha float64, daypart string) {
	if signed <= 0 {
		return
	}
	e.tasteWriteMu.Lock()
	defer e.tasteWriteMu.Unlock()
	defer e.persistTasteStateLocked(daypart)
	blob := index.Float32Bytes(e.Taste.Get())
	_ = e.Store.SaveProfile("global", blob)
	_ = e.Store.PruneProfiles("global", 50)

	prev, err := e.Store.LatestProfile(daypart)
	if err != nil || len(prev) == 0 || len(trackVec) == 0 {
		_ = e.Store.SaveProfile(daypart, blob)
		_ = e.Store.PruneProfiles(daypart, 50)
		return
	}
	v := index.BytesToFloat32(prev)
	if len(v) != len(trackVec) {
		_ = e.Store.SaveProfile(daypart, blob)
		_ = e.Store.PruneProfiles(daypart, 50)
		return
	}
	a := float32(alpha)
	if a <= 0 {
		a = 0.1
	}
	w := float32(signed)
	for i := range v {
		v[i] = (1-a)*v[i] + a*w*trackVec[i]
	}
	index.Normalize(v)
	_ = e.Store.SaveProfile(daypart, index.Float32Bytes(v))
	_ = e.Store.PruneProfiles(daypart, 50)
}

func (e *Engine) persistTasteState(daypart string) {
	e.tasteWriteMu.Lock()
	defer e.tasteWriteMu.Unlock()
	e.persistTasteStateLocked(daypart)
}

func (e *Engine) persistTasteStateLocked(daypart string) {
	if e.TasteState == nil {
		return
	}
	state := e.TasteState.Daypart(daypart)
	if len(state.Vector) > 0 {
		_ = e.Store.UpsertTasteState(db.TasteStateRow{
			Key:            "daypart:" + daypart,
			PositiveVector: index.Float32Bytes(state.Vector),
			EmbeddingDim:   len(state.Vector), PositiveSamples: state.Samples,
		})
	}
	negatives := e.TasteState.PersistentNegatives()
	{ // written even when empty, so an undone last dislike doesn't come back on restart
		payload, _ := json.Marshal(negatives)
		_ = e.Store.UpsertTasteState(db.TasteStateRow{
			Key: "persistent_negative", NegativeSamples: len(negatives),
			NegativePrototypesJSON: string(payload),
		})
	}
	e.rebuildTasteCentroids()
}

func (e *Engine) rebuildTasteCentroids() {
	rows, err := e.Store.PositiveTasteSamples(400)
	if err != nil {
		return
	}
	samples := make([]taste.Sample, 0, len(rows))
	for _, row := range rows {
		indexRow, ok := e.Idx.RowOf(row.TrackID)
		if !ok {
			continue
		}
		samples = append(samples, taste.Sample{
			TrackID: row.TrackID, Vector: e.Idx.Vector(indexRow),
			Weight: row.Weight, At: row.At,
		})
	}
	if len(samples) == 0 {
		_ = e.Store.ReplaceTasteCentroids(taste.CentroidAlgorithmVersion, nil)
		return
	}
	var warm []taste.Centroid
	if stored, err := e.Store.LoadTasteCentroids(taste.CentroidAlgorithmVersion); err == nil {
		for _, row := range stored {
			warm = append(warm, taste.Centroid{
				Vector:      index.BytesToFloat32(row.Vector),
				Mass:        row.Mass,
				SampleCount: row.SampleCount,
			})
		}
	}
	centroids := taste.WeightedSphericalCentroids(samples, taste.CentroidOptions{
		WarmStart: warm, Seed: 1,
	})
	out := make([]db.TasteCentroidRow, 0, len(centroids))
	for i, centroid := range centroids {
		out = append(out, db.TasteCentroidRow{
			Index: i, Vector: index.Float32Bytes(centroid.Vector),
			EmbeddingDim: len(centroid.Vector), Mass: centroid.Mass,
			SampleCount: centroid.SampleCount, AlgorithmVersion: taste.CentroidAlgorithmVersion,
		})
	}
	_ = e.Store.ReplaceTasteCentroids(taste.CentroidAlgorithmVersion, out)
}
