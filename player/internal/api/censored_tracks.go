package api

import (
	"encoding/json"
	"net/http"
)

func (s *Server) handleCensoredTracksList(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	tracks, err := s.Store.CensoredTracks()
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "db", err.Error())
		return
	}
	writeJSON(w, map[string]any{"tracks": tracks})
}

func (s *Server) handleCensoredTrackChange(w http.ResponseWriter, r *http.Request) {
	var req struct {
		TrackID int64 `json:"track_id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.TrackID <= 0 {
		writeErr(w, http.StatusBadRequest, "track_id_required", "positive track_id required")
		return
	}

	if r.Method == http.MethodDelete {
		removed, err := s.Store.RemoveCensoredTrack(req.TrackID)
		if err != nil {
			writeErr(w, http.StatusInternalServerError, "db", err.Error())
			return
		}
		writeJSON(w, map[string]any{"ok": true, "removed": removed})
		return
	}

	found, err := s.Store.AddCensoredTrack(req.TrackID)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "db", err.Error())
		return
	}
	if !found {
		writeErr(w, http.StatusNotFound, "not_found", "track not found")
		return
	}
	writeJSON(w, map[string]any{"ok": true})
}
