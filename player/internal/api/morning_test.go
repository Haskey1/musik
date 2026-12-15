package api

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/torwin-job/musik/player/internal/index"
)

func TestMorningArchive(t *testing.T) {
	day := time.Date(2026, 1, 1, 0, 0, 0, 0, morningZone)
	path := filepath.Join(t.TempDir(), "example.mp3")
	if err := os.WriteFile(path, []byte("audio"), 0600); err != nil {
		t.Fatal(err)
	}
	meta := []index.Meta{
		{ID: 1, Path: path, CreatedAt: day.Add(12 * time.Hour)},
		{ID: 2, Path: path, CreatedAt: day.Add(12*time.Hour - time.Second)},
		{ID: 3, Path: path, CreatedAt: day.UTC()},
		{ID: 4, Path: path + ".missing", CreatedAt: day},
		{ID: 5, Path: path, CreatedAt: day.Add(-time.Second)},
	}
	s := Server{Idx: &index.Index{Meta: meta, N: len(meta)}}
	for _, tc := range []struct {
		date        string
		code, count int
	}{
		{"", 200, 2}, {"2025-12-03", 200, 0}, {"2025-12-02", 400, 0}, {"2026-01-02", 400, 0}, {"invalid", 400, 0},
	} {
		w := httptest.NewRecorder()
		s.morningAt(w, httptest.NewRequest("GET", "/api/discover/morning?date="+tc.date, nil), day.Add(14*time.Hour))
		if w.Code != tc.code || strings.Contains(w.Body.String(), "example.mp3") {
			t.Fatalf("%s: %s", tc.date, w.Body.String())
		}
		if tc.code == 200 {
			var got struct {
				Date   string
				Tracks []morningTrack
			}
			if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil || got.Tracks == nil || len(got.Tracks) != tc.count || (tc.count == 2 && (got.Date != "2026-01-01" || got.Tracks[0].ID != 3 || got.Tracks[1].ID != 2)) {
				t.Fatal(w.Body.String())
			}
		}
	}
}
