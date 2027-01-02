package playback

import (
	"database/sql"
	"errors"
	"slices"
	"time"

	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/queue"
	"github.com/torwin-job/musik/player/internal/taste"
)

type Event struct {
	Type         string   `json:"type"`
	EventID      string   `json:"event_id"`
	ImpressionID string   `json:"impression_id"`
	ClientID     string   `json:"client_id"`
	DeviceID     string   `json:"device_id"`
	TrackID      int64    `json:"track_id"`
	SessionID    string   `json:"session_id"`
	PositionSec  *float64 `json:"position_sec"`
	DurationSec  *float64 `json:"duration_sec"`
	ListenedSec  *float64 `json:"listened_sec"`
	Reason       string   `json:"reason"`
}

type EventResult struct {
	OK           bool
	Unknown      bool
	Ignored      bool
	IgnoreReason string
	Rating       string
	Flipped      bool
	SignedWeight float64
	NextID       int64
	Ended        bool
	IsEnd        bool
	IsRate       bool
	Error        string
	Conflict     bool
}

func (e *Engine) ApplyEvent(sess *Session, ev Event) EventResult {
	ev.SessionID = sess.ID
	if sess.Mode == "share" {
		if ev.Type == "track_end" || ev.Type == "skip" {
			nextID := e.Advance(sess)
			return EventResult{OK: true, IsEnd: true, NextID: nextID, Ended: nextID == 0}
		}
		return EventResult{OK: true, Ignored: true, IgnoreReason: "public_share_not_owner_feedback"}
	}
	if ev.EventID == "" {
		ev.EventID = db.NewID()
	}
	repeating := ev.Type == "track_end" && ev.Reason == "repeat"
	failed := ev.Type == "playback_error"
	terminal := ev.Type == "track_end" || ev.Type == "skip" || failed
	lifecycleEvent := terminal || ev.Type == "track_start" || ev.Type == "progress"
	explicit := ev.ImpressionID != ""
	if ev.ImpressionID == "" && len(sess.DailyIDs) > 0 && ev.TrackID == sess.Current {
		ev.ImpressionID = sess.CurrentItem.ImpressionID
	}
	ref, err := e.Store.ResolveImpression(ev.ImpressionID, sess.ID, ev.TrackID)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		if errors.Is(err, db.ErrAmbiguousImpression) {
			return EventResult{Error: err.Error(), Conflict: true}
		}
		return EventResult{Error: err.Error()}
	}
	if err == nil {
		ev.ImpressionID = ref.ImpressionID
	}
	var queuedStart queue.Item
	if lifecycleEvent {
		current := ev.TrackID == sess.Current && ev.ImpressionID == sess.CurrentItem.ImpressionID
		if !current && ev.Type == "track_start" && len(sess.DailyIDs) == 0 && !ref.Played && !ref.Closed {
			// A client can start a still-pending item from the radio queue ahead
			// of the server. Its impression becomes the current occurrence.
			for _, item := range sess.Queue {
				if item.TrackID == ev.TrackID && item.ImpressionID == ev.ImpressionID {
					queuedStart = item
					break
				}
			}
		}
		unboundLegacy := !explicit && ev.ImpressionID == "" && ev.TrackID == sess.Current && !repeating
		if ref.Closed || (explicit && err != nil) || (!current && queuedStart.TrackID == 0 && !unboundLegacy) ||
			(repeating && ref.ImpressionID == "") {
			reason := "stale_playback"
			if terminal && ref.Closed && !repeating && !failed {
				reason = "already_closed"
			}
			return EventResult{OK: true, IsEnd: terminal, Ignored: true, IgnoreReason: reason, NextID: sess.Current}
		}
	}
	source := "manual"
	requestID := ""
	played := false
	if err == nil {
		source, requestID = ref.Source, ref.RequestID
		played = ref.Played
	}
	event := func(outcome string, ratio float64) db.LifecycleEvent {
		return db.LifecycleEvent{
			EventID: ev.EventID, Type: ev.Type, TrackID: ev.TrackID,
			SessionID: sess.ID, ImpressionID: ev.ImpressionID,
			RequestID: requestID, Source: source, ClientID: ev.ClientID,
			DeviceID: ev.DeviceID, Reason: ev.Reason,
			PositionSec: ev.PositionSec, DurationSec: ev.DurationSec,
			ListenedSec: ev.ListenedSec, ListenedRatio: ratio, Outcome: outcome,
		}
	}
	// A restored session has no in-memory high-water mark. Seed it once,
	// including when the first event after restart is another progress tick.
	if (ev.Type == "progress" || (terminal && !failed)) && ref.Played &&
		ev.ImpressionID != "" && sess.progressID != ev.ImpressionID {
		saved, err := e.Store.ProgressSeconds(sess.ID, ev.TrackID, ev.ImpressionID)
		if err != nil {
			return EventResult{Error: err.Error()}
		}
		sess.progressID, sess.progressSeconds = ev.ImpressionID, saved
	}
	transitionFrom := sess.Prev
	if ref.Repeat {
		transitionFrom = 0
	} else if queuedStart.TrackID != 0 && queuedStart.TrackID != sess.Current {
		transitionFrom = sess.Current
	}
	switch ev.Type {
	case "track_start":
		if ref.Played {
			return EventResult{OK: true, Ignored: true, IgnoreReason: "duplicate_event"}
		}
		start := event("", 0)
		start.PlayIntent = sess.CurrentItem.Intent
		if queuedStart.TrackID != 0 {
			start.PlayIntent = queuedStart.Intent
		}
		if queuedStart.TrackID != 0 && queuedStart.ImpressionID != sess.CurrentItem.ImpressionID {
			start.DisplacedImpressionID = sess.CurrentItem.ImpressionID
		}
		lifecycle, err := e.Store.ApplyLifecycleEvent(start)
		if err != nil {
			return EventResult{Error: err.Error()}
		}
		if !lifecycle.Inserted || (ev.ImpressionID != "" && !lifecycle.LifecycleChanged) {
			return EventResult{OK: true, Ignored: true, IgnoreReason: "duplicate_event"}
		}
		if queuedStart.TrackID != 0 {
			e.rememberBack(sess)
			sess.Prev = sess.Current
			sess.CurrentItem = queuedStart
		}
		sess.Current = ev.TrackID
		e.ExcludeTrack(sess, ev.TrackID)
		if len(sess.DailyIDs) == 0 {
			e.dropFromQueue(sess, ev.TrackID)
		}
		if lifecycle.LifecycleChanged {
			e.Idx.BumpShownLocal(ev.TrackID)
			_ = e.Store.BumpRecStats(ev.TrackID, 1, 0, 0)
		}
		sess.progressID, sess.progressSeconds = ev.ImpressionID, 0
		sess.LastProgressWrite = time.Time{}
		if transitionFrom != 0 && transitionFrom != ev.TrackID {
			_ = e.Store.BumpTransition(transitionFrom, ev.TrackID, 1.0)
			e.BumpTransitionMem(transitionFrom, ev.TrackID, 1.0)
		}
		if len(sess.DailyIDs) == 0 && len(sess.Queue) < e.Cfg.QueueSize/2 {
			e.RefreshQueue(sess, ev.TrackID, "refill")
		} else if queuedStart.TrackID != 0 {
			e.persistLocked(sess)
		}
		return EventResult{OK: true}

	case "progress":
		if !ref.Played && ev.ImpressionID != "" {
			return EventResult{OK: true, Ignored: true, IgnoreReason: "missing_start"}
		}
		if sess.LastProgressWrite.IsZero() ||
			time.Since(sess.LastProgressWrite) >= 45*time.Second {
			result, err := e.Store.ApplyLifecycleEvent(event("", 0))
			if err != nil {
				return EventResult{Error: err.Error()}
			}
			if !result.Inserted {
				return EventResult{OK: true, Ignored: true, IgnoreReason: "duplicate_event"}
			}
			sess.LastProgressWrite = time.Now()
		}
		// Keep the high-water mark even between throttled DB writes.
		if ev.ListenedSec != nil && ev.ImpressionID != "" && sess.progressID == ev.ImpressionID {
			sess.progressSeconds = max(sess.progressSeconds, *ev.ListenedSec)
		}
		if len(sess.DailyIDs) == 0 &&
			sess.Current != 0 &&
			len(sess.Queue) < e.Cfg.QueueSize/2 &&
			time.Since(sess.LastQueueAt) >= 15*time.Second {
			e.RefreshQueue(sess, sess.Current, "refill")
		}
		return EventResult{OK: true}

	case "track_end", "skip", "playback_error":
		reason := ev.Reason
		if ev.Type == "skip" && reason == "" {
			reason = "skipped"
		}
		listened := 0.0
		if ev.ListenedSec != nil {
			listened = *ev.ListenedSec
		} else if ev.PositionSec != nil {
			listened = *ev.PositionSec
		}
		dur := 0.0
		if ev.DurationSec != nil && *ev.DurationSec > 0 {
			dur = *ev.DurationSec
		} else if row, ok := e.Idx.RowOf(ev.TrackID); ok {
			dur = e.Idx.MetaAt(row).Duration
		}
		// Some clients reset their counter just before end/skip. Recover only
		// actual listening within this occurrence, never an old play or a seek.
		if !failed && ref.Played && ev.ImpressionID != "" {
			high := sess.progressSeconds
			if high > 0 {
				if ev.ListenedSec == nil {
					listened = high
				} else {
					listened = max(listened, high)
				}
			}
			if dur > 0 {
				listened = min(listened, dur)
			}
			listened = max(0, listened)
			if ev.ListenedSec != nil || high > 0 {
				ev.ListenedSec = &listened
			}
		}
		ratio := 0.0
		if dur > 0 {
			ratio = listened / dur
		}
		if ratio < 0 {
			ratio = 0
		}
		if ratio > 1 {
			ratio = 1
		}
		outcome := "partial"
		if failed {
			outcome = "abandoned"
		} else if ratio >= 0.8 || (reason == "completed" && (ev.ListenedSec == nil || (dur <= 0 && listened > 0))) {
			// A client may report completion after seeking to the end. Prefer
			// elapsed audio when available, retaining the legacy reason fallback.
			outcome = "finished"
		} else if (ev.Type == "skip" || reason == "skipped") && ratio < 0.3 {
			outcome = "early_skip"
		}
		var lifecycle db.LifecycleResult
		var repeatItem queue.Item
		var err error
		if repeating {
			item, request, impression := e.currentImpression(sess, sess.Current, "manual", "repeat")
			item.Intent = "repeat"
			repeatItem = item
			// Drain older asynchronous snapshots before writing the new current
			// occurrence in the same transaction as the terminal event.
			e.flush()
			lifecycle, err = e.Store.ApplyRepeatEvent(event(outcome, ratio), request, impression, playSessionRow(sess, item))
		} else {
			lifecycle, err = e.Store.ApplyLifecycleEvent(event(outcome, ratio))
		}
		if err != nil {
			return EventResult{Error: err.Error()}
		}
		if !lifecycle.Inserted {
			return EventResult{
				OK: true, IsEnd: true, Ignored: true, IgnoreReason: "duplicate_or_closed_event",
				NextID: sess.Current,
			}
		}
		if lifecycle.AlreadyClosed || !lifecycle.LifecycleChanged {
			return EventResult{OK: true, IsEnd: true, Ignored: true, IgnoreReason: "already_closed", NextID: sess.Current}
		}
		if lifecycle.Abandoned || failed {
			// A decoder failure or a missing start leaves no training signal.
			if repeating {
				sess.CurrentItem = repeatItem
				sess.LastProgressWrite = time.Time{}
				return EventResult{OK: true, IsEnd: true, NextID: sess.Current}
			}
			nextID := e.Advance(sess)
			return EventResult{OK: true, IsEnd: true, NextID: nextID, Ended: nextID == 0}
		}
		signed, action := taste.WeightFromListen(listened, dur, reason)
		daypart := db.DayPart(time.Now().Hour())
		var finishedVector []float32
		if row, ok := e.Idx.RowOf(ev.TrackID); ok {
			vector := e.Idx.Vector(row)
			if outcome == "finished" {
				if signed <= 0 {
					signed = 1
				}
				e.TasteState.UpdatePositive(vector, signed, e.Cfg.TasteAlpha, daypart, &sess.TasteState)
				finishedVector = slices.Clone(vector)
			} else if outcome == "early_skip" && !sess.PersonalRadio() {
				e.TasteState.AddEarlySkip(&sess.TasteState, vector, 1-ratio)
				signed = 0
			} else {
				signed = 0
			}
			_ = action
		}
		if outcome == "early_skip" {
			_ = e.Store.BumpRecStats(ev.TrackID, 0, 1, 0)
			e.Idx.BumpSkipEarlyLocal(ev.TrackID)
			if !sess.PersonalRadio() {
				e.noteClusterSkip(sess, ev.TrackID)
			}
		}
		if outcome == "finished" {
			_ = e.Store.BumpRecStats(ev.TrackID, 0, 0, 1)
			e.Idx.BumpCompletedLocal(ev.TrackID)
		}
		if transitionFrom != 0 && transitionFrom != ev.TrackID {
			provenance := "radio"
			if sess.CurrentItem.Source == "manual" {
				provenance = "manual"
			}
			_ = e.Store.RecordOutcomeTransition(transitionFrom, ev.TrackID, outcome, provenance)
		}
		e.ObserveExploreOutcome(source, outcome, true)
		e.ExcludeTrack(sess, ev.TrackID)
		if len(sess.DailyIDs) == 0 && !repeating {
			e.dropFromQueue(sess, ev.TrackID)
		}
		var result EventResult
		if repeating {
			sess.CurrentItem = repeatItem
			sess.LastProgressWrite = time.Time{}
			e.persistLocked(sess)
			result = EventResult{OK: true, IsEnd: true, NextID: sess.Current}
		} else {
			if sess.PersonalRadio() && ev.TrackID == sess.Current {
				if reason := e.personalRadioEnd(sess, ev, outcome); reason != "" {
					e.RefreshQueue(sess, ev.TrackID, reason)
				}
			}
			nextID := e.Advance(sess)
			result = EventResult{OK: true, IsEnd: true, NextID: nextID, Ended: nextID == 0}
		}
		if len(finishedVector) > 0 {
			// Keep the updated in-memory taste for the refill. Disk writes and
			// centroid rebuilding can run after advancing and warming the stream.
			contextIDs := slices.Clone(sess.ActiveContextIDs)
			e.enqueue(func() {
				e.persistTaste(finishedVector, signed, e.Cfg.TasteAlpha, daypart)
				e.learnContexts(contextIDs, finishedVector, 1)
			})
		}
		result.SignedWeight = signed
		return result

	case "like", "dislike":
		if sess.Rated == nil {
			sess.Rated = map[int64]string{}
		}
		prev := sess.Rated[ev.TrackID]
		if prev == ev.Type {
			return EventResult{
				OK: true, IsRate: true, Ignored: true,
				IgnoreReason: "already_" + ev.Type, Rating: prev,
			}
		}
		lifecycle, err := e.Store.ApplyLifecycleEvent(event("", 0))
		if err != nil {
			return EventResult{Error: err.Error()}
		}
		if !lifecycle.Inserted {
			return EventResult{
				OK: true, IsRate: true, Ignored: true,
				IgnoreReason: "duplicate_event", Rating: prev,
			}
		}
		if row, ok := e.Idx.RowOf(ev.TrackID); ok {
			vec := e.Idx.Vector(row)
			if ev.Type == "like" {
				daypart := db.DayPart(time.Now().Hour())
				e.TasteState.UpdatePositive(vec, taste.LikeWeight(), e.Cfg.TasteAlpha,
					daypart, &sess.TasteState)
				e.persistTaste(vec, taste.LikeWeight(), e.Cfg.TasteAlpha, daypart)
			} else {
				e.TasteState.AddDislike(vec, -taste.DislikeWeight())
				e.persistTasteState(db.DayPart(time.Now().Hour()))
			}
		}
		sess.Rated[ev.TrackID] = ev.Type
		e.ObserveExploreOutcome(source, ev.Type, played)
		if len(sess.DailyIDs) == 0 {
			e.RefreshQueue(sess, sess.Current, ev.Type)
		} else {
			sess.UpdatedAt = time.Now()
			e.persistLocked(sess)
		}
		return EventResult{
			OK: true, IsRate: true, Rating: ev.Type, Flipped: prev != "",
		}

	case "undislike":
		// «Снять дизлайк»: an undislike event undoes the dislike in the history,
		// the counters and the taste. listening_history is append-only, so the
		// undo is recorded as a new event after the dislike.
		undone, err := e.Store.RevertDislike(ev.TrackID)
		if err != nil {
			return EventResult{Error: err.Error()}
		}
		delete(sess.Rated, ev.TrackID)
		if !undone {
			return EventResult{OK: true, IsRate: true, Ignored: true, IgnoreReason: "no_dislike"}
		}
		if row, ok := e.Idx.RowOf(ev.TrackID); ok {
			e.TasteState.RemoveDislike(e.Idx.Vector(row), -taste.DislikeWeight())
			e.persistTasteState(db.DayPart(time.Now().Hour()))
		}
		if len(sess.DailyIDs) > 0 {
			sess.UpdatedAt = time.Now()
			e.persistLocked(sess)
		}
		return EventResult{OK: true, IsRate: true}

	default:
		return EventResult{Unknown: true}
	}
}
