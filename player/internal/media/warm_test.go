package media

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestStreamWarmEvictsOldestByTotalSize(t *testing.T) {
	cache := newStreamWarm(10)
	cache.put(1, warmEntry{bytes: make([]byte, 4)})
	cache.put(2, warmEntry{bytes: make([]byte, 4)})
	if _, ok := cache.get(1); !ok { // 1 becomes most recent
		t.Fatal("entry 1 missing")
	}
	cache.put(3, warmEntry{bytes: make([]byte, 4)})
	if _, ok := cache.get(2); ok {
		t.Fatal("least recently used entry 2 should be evicted")
	}
	if cache.bytes != 8 {
		t.Fatalf("bytes=%d, want 8", cache.bytes)
	}
	cache.put(4, warmEntry{bytes: make([]byte, 11)})
	if _, ok := cache.get(4); ok || cache.bytes != 8 {
		t.Fatalf("oversized entry must not be cached; bytes=%d", cache.bytes)
	}
}

func TestWarmEntryExpiresWhenTrackAtSamePathChanges(t *testing.T) {
	path := filepath.Join(t.TempDir(), "song.m4a")
	if err := os.WriteFile(path, []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	service := &Service{warm: newStreamWarm(32)}
	service.loadWarmFromFile(1, path, path, "audio/mp4")
	if entry, ok := service.freshWarm(1, path); !ok || string(entry.bytes) != "old" {
		t.Fatalf("unexpected warm entry: %q, valid=%v", entry.bytes, ok)
	}
	if err := os.WriteFile(path, []byte("new"), 0o600); err != nil {
		t.Fatal(err)
	}
	now := time.Now().Add(time.Minute)
	if err := os.Chtimes(path, now, now); err != nil {
		t.Fatal(err)
	}
	if _, ok := service.freshWarm(1, path); ok {
		t.Fatal("warm cache still serves the old track after replacement")
	}
}
