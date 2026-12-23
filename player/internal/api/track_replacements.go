package api

import (
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/torwin-job/musik/player/internal/db"
)

func (s *Server) replacementReviewer(w http.ResponseWriter, r *http.Request) bool {
	w.Header().Set("Cache-Control", "private, no-store")
	if !s.Cfg.MultiUser {
		return true
	}
	p := caller(r)
	if p != nil {
		admin, err := s.Store.UserIsAdmin(r.Context(), p.UserID)
		if err == nil && admin {
			return true
		}
	}
	writeErr(w, http.StatusForbidden, "admin_required", "Замена доступна администратору медиатеки")
	return false
}

func (s *Server) handleTrackReplacements(w http.ResponseWriter, r *http.Request) {
	if !s.replacementReviewer(w, r) {
		return
	}
	tracks, err := s.Store.TrackReplacements(r.Context(), 0)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "db", "Очередь замен недоступна")
		return
	}
	writeJSON(w, map[string]any{"tracks": tracks})
}

func (s *Server) replacementTrack(w http.ResponseWriter, r *http.Request) *db.TrackReplacement {
	if !s.replacementReviewer(w, r) {
		return nil
	}
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id < 1 {
		writeErr(w, http.StatusBadRequest, "bad_id", "Неверный ID трека")
		return nil
	}
	tracks, err := s.Store.TrackReplacements(r.Context(), id)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "db", "Очередь замен недоступна")
		return nil
	}
	if len(tracks) == 0 {
		writeErr(w, http.StatusNotFound, "not_found", "Замена не найдена")
		return nil
	}
	return &tracks[0]
}

func (s *Server) handleTrackReplacement(w http.ResponseWriter, r *http.Request) {
	if track := s.replacementTrack(w, r); track != nil {
		writeJSON(w, track)
	}
}

var replacementVideoID = regexp.MustCompile("^[a-zA-Z0-9_-]{11}$")

func (s *Server) handleTrackReplacementAction(w http.ResponseWriter, r *http.Request) {
	track := s.replacementTrack(w, r)
	if track == nil {
		return
	}
	var req struct {
		Query     string `json:"query"`
		VideoID   string `json:"video_id"`
		Action    string `json:"action"`
		Revision  string `json:"revision"`
		Candidate int    `json:"candidate_id"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req); err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "Неверные данные замены")
		return
	}
	if req.Revision == "" || track.Revision != req.Revision {
		writeErr(w, http.StatusConflict, "stale_replacement", "Версии изменились. Обнови список.")
		return
	}
	switch req.Action {
	case "search", "add_candidate":
		switch track.Status {
		case "review", "not_found", "search_failed", "rejected", "apply_failed":
		default:
			writeErr(w, 409, "stale_replacement", "Статус изменился. Обнови список.")
			return
		}
		req.Query = strings.TrimSpace(req.Query)
		if (req.Action == "search" && (req.Query == "" || utf8.RuneCountInString(req.Query) > 180)) ||
			(req.Action == "add_candidate" && !replacementVideoID.MatchString(req.VideoID)) {
			writeErr(w, 400, "bad_request", "Проверь запрос или выбранную версию")
			return
		}
		client := *s.HTTP
		if req.Action == "add_candidate" {
			client.Timeout = 3 * time.Minute
		}
		result, code, err := proxyWorkerWith(&client, s.Cfg.WorkerURL, "POST", "/track-replacements", map[string]any{
			"track_id": track.TrackID, "revision": track.Revision, "action": req.Action,
			"query": req.Query, "video_id": req.VideoID,
		})
		switch {
		case err == nil && code == 200 && result != nil:
			writeJSON(w, result)
		case code == 409:
			writeErr(w, 409, "stale_replacement", "Версии изменились. Обнови список.")
		case code == 422:
			writeErr(w, 422, "unsuitable", "Такая запись уже есть или не подходит по длительности. Выбери другую.")
		case code == 429:
			writeErr(w, 429, "busy", "Поиск занят. Попробуй чуть позже.")
		default:
			writeErr(w, 502, "provider_error", "Не удалось получить версию с YouTube. Попробуй ещё раз.")
		}
		return
	case "approve", "retry_apply":
		if !hasReplacementCandidate(track, req.Candidate) {
			writeErr(w, http.StatusBadRequest, "bad_candidate", "Версия не найдена")
			return
		}
		if track.Selected != nil && *track.Selected == req.Candidate &&
			(track.Status == "applying" || track.Status == "replaced") {
			writeJSON(w, map[string]any{"ok": true})
			return
		}
		if req.Action == "retry_apply" && (track.Selected == nil || *track.Selected != req.Candidate) {
			writeErr(w, http.StatusConflict, "stale_replacement", "Подтверди поиск новых версий")
			return
		}
	case "reject", "retry_search":
	default:
		writeErr(w, http.StatusBadRequest, "bad_action", "Неизвестное действие")
		return
	}
	updated, err := s.Store.ChangeTrackReplacement(r.Context(), track.TrackID, req.Revision, req.Action, req.Candidate)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, "db", "Не удалось изменить замену")
		return
	}
	if !updated {
		writeErr(w, http.StatusConflict, "stale_replacement", "Статус изменился. Обнови список.")
		return
	}
	writeJSON(w, map[string]any{"ok": true})
}

func hasReplacementCandidate(track *db.TrackReplacement, id int) bool {
	for _, candidate := range track.Candidates {
		if candidate.ID == id {
			return true
		}
	}
	return false
}

func (s *Server) handleTrackReplacementPreview(w http.ResponseWriter, r *http.Request) {
	track := s.replacementTrack(w, r)
	if track == nil {
		return
	}
	id, err := strconv.Atoi(r.PathValue("candidate"))
	revision := r.PathValue("revision")
	decoded, hexErr := hex.DecodeString(revision)
	if err != nil || hexErr != nil || len(decoded) != 16 || revision != track.Revision ||
		track.Status != "review" || !hasReplacementCandidate(track, id) {
		writeErr(w, http.StatusNotFound, "not_found", "Версия недоступна")
		return
	}
	path := filepath.Join(s.Cfg.DataRoot(), "track-replacements", strconv.FormatInt(track.TrackID, 10),
		revision, strconv.Itoa(id), "preview.m4a")
	file, err := os.Open(path)
	if err != nil {
		writeErr(w, http.StatusNotFound, "not_found", "Аудио недоступно")
		return
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		writeErr(w, http.StatusNotFound, "not_found", "Аудио недоступно")
		return
	}
	w.Header().Set("Content-Type", "audio/mp4")
	http.ServeContent(w, r, "preview.m4a", info.ModTime(), file)
}
