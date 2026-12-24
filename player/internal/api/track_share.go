package api

import (
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"html/template"
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/torwin-job/musik/player/internal/index"
)

//go:embed track_share.html
var trackPageHTML string
var trackPage = template.Must(template.New("track").Parse(trackPageHTML))
var shareToken = regexp.MustCompile("^[1-9][0-9]{0,18}-[0-9a-f]{32}$")
var previewJobs = make(chan struct{}, 2)

const shareLife = 30 * 24 * time.Hour

type trackCard struct {
	ID                             int64
	Title, Description, URL, Start string
	Cover                          bool
	Expires                        time.Time
}

func (s *Server) shareTrack(id int64) (index.Meta, bool) {
	row, ok := s.Idx.RowOf(id)
	if !ok {
		return index.Meta{}, false
	}
	m := s.Idx.MetaAt(row)
	return m, m.ID == id && m.Path != ""
}

func (s *Server) shareRoot() string { return filepath.Join(s.Cfg.DataRoot(), "track-shares") }

func timestamp(sec int) string { return fmt.Sprintf("%d:%02d", sec/60, sec%60) }

func (s *Server) handleTrackShare(w http.ResponseWriter, r *http.Request) {
	var req struct {
		TrackID int64 `json:"track_id"`
		Start   int   `json:"start"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req) != nil || req.TrackID <= 0 || req.Start < 0 {
		writeErr(w, 400, "invalid", "invalid track or start")
		return
	}
	m, ok := s.shareTrack(req.TrackID)
	if !ok {
		writeErr(w, 404, "not_found", "track unavailable")
		return
	}
	if req.Start > 0 && float64(req.Start) >= m.Duration {
		writeErr(w, 400, "invalid", "start outside track")
		return
	}
	select {
	case previewJobs <- struct{}{}:
		defer func() { <-previewJobs }()
	default:
		writeErr(w, 429, "busy", "try again")
		return
	}
	random, err := randomToken(16)
	token := strconv.FormatInt(m.ID, 10) + "-" + random
	root := s.shareRoot()
	dir := filepath.Join(root, token)
	if err != nil || os.MkdirAll(root, 0700) != nil || os.Mkdir(dir, 0700) != nil {
		writeErr(w, 500, "storage", "cannot create preview")
		return
	}
	ready := false
	defer func() {
		if !ready {
			os.RemoveAll(dir)
		}
	}()
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	clip := filepath.Join(dir, "clip.mp3")
	err = exec.CommandContext(ctx, s.Cfg.FFmpegPath, "-nostdin", "-v", "error", "-ss", strconv.Itoa(req.Start), "-i", m.Path, "-map", "0:a:0", "-t", "30", "-map_metadata", "-1", "-map_chapters", "-1", "-ac", "2", "-ar", "44100", "-c:a", "libmp3lame", "-b:a", "128k", clip).Run()
	if st, e := os.Stat(clip); err != nil || e != nil || st.Size() < 1000 {
		writeErr(w, 422, "preview", "cannot encode preview")
		return
	}
	card := trackCard{ID: m.ID, Title: m.Title, URL: strings.TrimRight(s.publicBase(r), "/") + "/open/preview/" + token, Start: timestamp(req.Start), Expires: time.Now().UTC().Add(shareLife)}
	if card.Title == "" {
		card.Title = "Трек"
	}
	var parts []string
	for _, v := range []string{m.Artist, m.Album, timestamp(int(m.Duration))} {
		if v != "" {
			parts = append(parts, v)
		}
	}
	card.Description = strings.Join(parts, " · ")
	if m.ArtworkPath != "" {
		card.Cover = exec.CommandContext(ctx, s.Cfg.FFmpegPath, "-nostdin", "-v", "error", "-i", m.ArtworkPath, "-frames:v", "1", "-vf", "scale=640:640:force_original_aspect_ratio=decrease", "-map_metadata", "-1", filepath.Join(dir, "cover.jpg")).Run() == nil
	}
	data, err := json.Marshal(card)
	if err != nil || os.WriteFile(filepath.Join(dir, "card.json"), data, 0600) != nil {
		writeErr(w, 500, "storage", "cannot save preview")
		return
	}
	ready = true
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, map[string]any{"url": card.URL, "expires_at": card.Expires})
	pruneShares(root)
}

// Only remove expired snapshots under the dedicated share directory.
func pruneShares(root string) {
	entries, _ := os.ReadDir(root)
	for _, entry := range entries {
		if entry.IsDir() && shareToken.MatchString(entry.Name()) {
			if info, err := entry.Info(); err == nil && time.Since(info.ModTime()) > shareLife+time.Hour {
				os.RemoveAll(filepath.Join(root, entry.Name()))
			}
		}
	}
}

func (s *Server) handleTrackPreview(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Robots-Tag", "noindex, nofollow")
	token := r.PathValue("token")
	if !shareToken.MatchString(token) {
		http.NotFound(w, r)
		return
	}
	dir := filepath.Join(s.shareRoot(), token)
	var card trackCard
	data, err := os.ReadFile(filepath.Join(dir, "card.json"))
	if err != nil || json.Unmarshal(data, &card) != nil || !time.Now().Before(card.Expires) {
		http.NotFound(w, r)
		return
	}
	switch r.PathValue("asset") {
	case "":
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		nonce, err := randomToken(16)
		if err != nil {
			http.Error(w, "preview unavailable", 500)
			return
		}
		w.Header().Set("Content-Security-Policy", "script-src 'nonce-"+nonce+"'; default-src 'none'; img-src 'self'; media-src 'self'; style-src 'unsafe-inline'; frame-ancestors 'none'")
		_ = trackPage.Execute(w, struct {
			trackCard
			Nonce string
		}{card, nonce})
	case "clip.mp3", "cover.jpg":
		if r.PathValue("asset") == "cover.jpg" && !card.Cover {
			http.NotFound(w, r)
			return
		}
		http.ServeFile(w, r, filepath.Join(dir, r.PathValue("asset")))
	default:
		http.NotFound(w, r)
	}
}

// Sample the decoded mono signal in bounded buckets for the iOS picker.
func (s *Server) handleTrackWave(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || id <= 0 {
		writeErr(w, 400, "invalid", "invalid track")
		return
	}
	m, ok := s.shareTrack(id)
	if !ok || m.Duration <= 0 || m.Duration > 1800 {
		writeErr(w, 404, "not_found", "waveform unavailable")
		return
	}
	select {
	case previewJobs <- struct{}{}:
		defer func() { <-previewJobs }()
	default:
		writeErr(w, 429, "busy", "try again")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	raw, err := exec.CommandContext(ctx, s.Cfg.FFmpegPath, "-nostdin", "-v", "error", "-i", m.Path, "-map", "0:a:0", "-t", fmt.Sprint(m.Duration), "-ac", "1", "-ar", "8000", "-f", "u8", "pipe:1").Output()
	if err != nil || len(raw) == 0 {
		writeErr(w, 422, "waveform", "cannot decode")
		return
	}
	peaks := make([]float64, 120)
	for i, b := range raw {
		k := i * len(peaks) / len(raw)
		peaks[k] = math.Max(peaks[k], math.Abs(float64(b)-128)/128)
	}
	writeJSON(w, peaks)
}
