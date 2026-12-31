package api

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/torwin-job/musik/player/internal/config"
	"github.com/torwin-job/musik/player/internal/db"
)

type serviceTransport func(*http.Request) (*http.Response, error)

func (f serviceTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestMusicServicesProfileBoundary(t *testing.T) {
	s := Server{Cfg: config.Config{MultiUser: true}}
	p := &principal{Profile: db.Profile{ID: "owner"}, DeviceToken: true}
	request := func(body string) *http.Request {
		r := httptest.NewRequest("POST", "https://example.test/api/services/yandex", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer device")
		r.Header.Set("X-Musik-Profile", "other")
		return r.WithContext(context.WithValue(r.Context(), principalKey{}, p))
	}
	w := httptest.NewRecorder()
	s.handleServiceProfile(w, request(""))
	if w.Code != 200 || !strings.Contains(w.Body.String(), "owner") {
		t.Fatal(w.Code)
	}
	p.DeviceToken = false
	w = httptest.NewRecorder()
	s.handleServiceProfile(w, request(""))
	if w.Code != 403 {
		t.Fatal(w.Code)
	}
	p.DeviceToken = true
	key := strings.Repeat("x", 32)
	t.Setenv("MUSIK_SERVICES_KEY", key)
	old := servicesClient
	defer func() { servicesClient = old }()
	calls := 0
	servicesClient = &http.Client{Transport: serviceTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		b, _ := io.ReadAll(r.Body)
		if strings.Contains(string(b), `"action":"morning"`) && !strings.Contains(string(b), `"wave":20`) {
			t.Fatal("missing morning limits")
		}
		if r.Header.Get("Authorization") != "Bearer "+key || r.Header.Get("X-Musik-Profile") != "owner" || strings.Contains(string(b), "other") {
			t.Fatal("untrusted identity")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"linked":true}`))}, nil
	})}
	for _, tc := range []struct {
		body   string
		status int
	}{
		{`{"action":"sync","revision":"r","profile_id":"other"}`, 200},
		{`{"action":"scheduled","revision":"r"}`, 400},
		{`{"action":"run_morning","revision":"r"}`, 400},
		{`{"action":"morning","revision":"r","morning":{"enabled":true,"days":[1],"time":"07:00","limits":{"wave":20}}}`, 200},
		{`{"action":"playlists","revision":"r"}`, 200},
		{`{"action":"download","revision":"r"}`, 200},
		{`{"action":"disconnect"}`, 400},
		{`{"action":"sync","revision":"r","token":"unexpected"}`, 400},
	} {
		w = httptest.NewRecorder()
		s.handleYandexService(w, request(tc.body))
		if w.Code != tc.status || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatal(w.Code)
		}
	}
	t.Setenv("MUSIK_SERVICES_KEY", "")
	w = httptest.NewRecorder()
	s.handleYandexService(w, request(`{}`))
	if w.Code != 503 || calls != 4 {
		t.Fatal(w.Code, calls)
	}
}

func TestOwnedFileValidation(t *testing.T) {
	t.Setenv("MUSIK_SERVICES_KEY", strings.Repeat("x", 32))
	s := Server{Cfg: config.Config{MultiUser: true}}
	p := &principal{Profile: db.Profile{ID: "owner"}, DeviceToken: true}
	old := servicesClient
	defer func() { servicesClient = old }()
	calls := 0
	servicesClient = &http.Client{Transport: serviceTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		b, _ := io.ReadAll(r.Body)
		if r.URL.Path != "/yandex/files" || r.ContentLength != 3 || string(b) != "abc" || r.Header.Get("X-Musik-Profile") != "owner" || r.Header.Get("X-Musik-Format") != "flac" {
			t.Fatal("invalid file transfer")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"queued":true}`))}, nil
	})}
	rev := strings.Repeat("a", 64)
	for _, tc := range []struct {
		size     int64
		rev, ext string
		status   int
	}{
		{3, rev, "flac", 200}, {3, "", "mp3", 400}, {3, rev, "../wav", 415}, {-1, rev, "wav", 413}, {(64 << 20) + 1, rev, "mp3", 413},
	} {
		r := httptest.NewRequest("POST", "https://example.test/api/services/yandex/files", strings.NewReader("abc"))
		r.Header.Set("X-Musik-Profile", "other")
		r.Header.Set("X-Musik-Revision", tc.rev)
		r.Header.Set("X-Musik-Format", tc.ext)
		r.ContentLength = tc.size
		w := httptest.NewRecorder()
		s.handleYandexFile(w, r.WithContext(context.WithValue(r.Context(), principalKey{}, p)))
		if w.Code != tc.status {
			t.Fatal(w.Code)
		}
	}
	if calls != 1 {
		t.Fatal(calls)
	}
}
