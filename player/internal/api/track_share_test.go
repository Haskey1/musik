package api

import (
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/auth"
	"github.com/torwin-job/musik/player/internal/config"
	"github.com/torwin-job/musik/player/internal/db"
	"github.com/torwin-job/musik/player/internal/index"
)

func TestTrackPreview(t *testing.T) {
	dir := t.TempDir()
	cfg := config.Config{DataDir: dir, PublicBaseURL: "https://music.example", FFmpegPath: "ffmpeg"}
	idx := index.New(cfg)
	src := filepath.Join(dir, "silent.wav")
	art := filepath.Join(dir, "art.jpg")
	if err := idx.Load([]db.TrackRow{{ID: 7, Title: "<Song>", Artist: "Artist", Album: "Album", Duration: 45, Path: src, ArtworkPath: art, Embedding: index.Float32Bytes([]float32{1, 2}), Dim: 2}}); err != nil {
		t.Fatal(err)
	}
	s := &Server{Cfg: cfg, Idx: idx, Store: &db.Store{}}
	h := s.Handler()
	call := func(method, path, body, rg string, want int) string {
		t.Helper()
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		if rg != "" {
			r.Header.Set("Range", rg)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s got %d want %d", method, w.Code, want)
		}
		return w.Body.String()
	}
	call("POST", "/api/share/track", `{"track_id":7,"start":45}`, "", 400)
	call("POST", "/api/share/track", `{"track_id":7,"start":-1}`, "", 400)
	call("GET", "/open/preview/7", "", "", 404)
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("FFmpeg unavailable")
	}
	if out, err := exec.Command("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=8000:cl=mono", "-t", "45", src).CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	f, err := os.Create(art)
	if err != nil {
		t.Fatal(err)
	}
	if err = jpeg.Encode(f, image.NewRGBA(image.Rect(0, 0, 40, 40)), nil); err != nil {
		t.Fatal(err)
	}
	f.Close()
	var wave []float64
	if json.Unmarshal([]byte(call("GET", "/api/share/track/7/waveform", "", "", 200)), &wave) != nil || len(wave) != 120 {
		t.Fatal("waveform")
	}
	var result struct{ URL string }
	if err = json.Unmarshal([]byte(call("POST", "/api/share/track", `{"track_id":7,"start":5}`, "", 200)), &result); err != nil {
		t.Fatal(err)
	}
	// A recipient has no credentials, even when the owner shared from a
	// password-protected installation.
	s.Auth = auth.New(auth.Config{Password: "test-only"})
	h = s.Handler()
	call("POST", "/api/share/track", `{"track_id":7}`, "", 401)
	call("GET", "/api/share/track/7/waveform", "", "", 401)
	call("GET", "/api/stream/7", "", "", 401)
	page := call("GET", result.URL, "", "", 200)
	for _, part := range []string{"&lt;Song&gt;", "Artist · Album · 0:45", "0:05", "og:image", `location.href = "musik://track/7"`, "/open/preview/7-", result.URL + "/cover.jpg", "musik://track/7"} {
		if !strings.Contains(page, part) {
			t.Errorf("missing %s", part)
		}
	}
	call("GET", result.URL+"/cover.jpg", "", "", 200)
	call("GET", result.URL+"/card.json", "", "", 404)
	clip := call("GET", result.URL+"/clip.mp3?start=0", "", "", 200)
	if len(clip) < 470000 || len(clip) > 485000 {
		t.Fatalf("expected 30s at 128 kbps, got %d bytes", len(clip))
	}
	if call("GET", result.URL+"/clip.mp3", "", "bytes=50-99", 206) != clip[50:100] {
		t.Fatal("range")
	}
	token := filepath.Base(result.URL)
	data, _ := json.Marshal(trackCard{Expires: time.Now().Add(-time.Hour)})
	if err = os.WriteFile(filepath.Join(s.shareRoot(), token, "card.json"), data, 0600); err != nil {
		t.Fatal(err)
	}
	call(http.MethodGet, result.URL+"/clip.mp3", "", "", 404)
}
