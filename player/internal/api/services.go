package api

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"regexp"
	"time"
)

// Resolve an extras device to its immutable profile without exposing other profiles.
func (s *Server) handleServiceProfile(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	p := caller(r)
	if !s.Cfg.MultiUser || p == nil || !p.DeviceToken {
		writeErr(w, 403, "device_required", "Требуется устройство Musik")
		return
	}
	writeJSON(w, map[string]string{"profile_id": p.Profile.ID})
}

type serviceRequest struct {
	Action   string          `json:"action"`
	Token    string          `json:"token,omitempty"`
	Revision string          `json:"revision,omitempty"`
	Enabled  *bool           `json:"enabled,omitempty"`
	Morning  json.RawMessage `json:"morning,omitempty"`
}

var servicesClient = &http.Client{
	Timeout:       90 * time.Second,
	Transport:     &http.Transport{MaxIdleConnsPerHost: 4, IdleConnTimeout: 30 * time.Second},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

func (s *Server) handleYandexService(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	key := os.Getenv("MUSIK_SERVICES_KEY")
	p := caller(r)
	if !s.Cfg.MultiUser || p == nil || p.Profile.ID == "" || len(key) < 32 {
		writeErr(w, 503, "services_off", "Сервисы не настроены на сервере")
		return
	}
	input := serviceRequest{Action: "status"}
	if r.Method == http.MethodPost {
		input = serviceRequest{}
		if decodeSmall(w, r, &input) != nil {
			writeErr(w, 400, "bad_json", "Неверный запрос")
			return
		}
		switch input.Action {
		case "connect", "disconnect", "sync", "daily", "import", "download", "favorites", "morning", "playlists":
		default:
			writeErr(w, 400, "bad_action", "Неизвестное действие")
			return
		}
		if input.Revision == "" || (input.Action == "connect") != (input.Token != "") {
			writeErr(w, 400, "bad_request", "Проверьте параметры подключения")
			return
		}
	}
	payload, _ := json.Marshal(input)
	forwardMusicService(w, r, key, p.Profile.ID, bytes.NewReader(payload), false)
}

var serviceRevision = regexp.MustCompile("^[0-9a-f]{64}$")

// Only Extras users explicitly allowed by the installation can submit a tagged
// match to the importer's inbox. No filesystem path or catalog job is accepted.
func (s *Server) handleYandexFile(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	p := caller(r)
	key := os.Getenv("MUSIK_SERVICES_KEY")
	if !s.Cfg.MultiUser || p == nil || p.Profile.ID == "" || len(key) < 32 {
		writeErr(w, 503, "services_off", "Сервисы недоступны")
		return
	}
	if r.ContentLength < 1 || r.ContentLength > 64<<20 {
		writeErr(w, 413, "file_size", "Нужен файл до 64 МБ")
		return
	}
	if !serviceRevision.MatchString(r.Header.Get("X-Musik-Revision")) {
		writeErr(w, 400, "bad_revision", "Обновите подключение")
		return
	}
	switch r.Header.Get("X-Musik-Format") {
	case "flac", "mp3", "ogg", "opus", "wav", "m4a":
	default:
		writeErr(w, 415, "bad_format", "Неподдерживаемый тип файла")
		return
	}
	forwardMusicService(w, r, key, p.Profile.ID, http.MaxBytesReader(w, r.Body, 64<<20), true)
}

func forwardMusicService(w http.ResponseWriter, r *http.Request, key, profile string, body io.Reader, file bool) {
	endpoint := "http://extras-services:8793/yandex"
	if file {
		endpoint += "/files"
	}
	req, err := http.NewRequestWithContext(r.Context(), "POST", endpoint, body)
	if err != nil {
		writeErr(w, 503, "services_off", "Сервисы недоступны")
		return
	}
	req.Header.Set("Content-Type", "application/json")
	if file {
		req.ContentLength = r.ContentLength
		req.Header.Set("Content-Type", "application/octet-stream")
		req.Header.Set("X-Musik-Revision", r.Header.Get("X-Musik-Revision"))
		req.Header.Set("X-Musik-Format", r.Header.Get("X-Musik-Format"))
	}
	req.Header.Set("X-Musik-Profile", profile)
	req.Header.Set("Authorization", "Bearer "+key)
	resp, err := servicesClient.Do(req)
	if err != nil {
		writeErr(w, 503, "services_off", "Сервисы недоступны")
		return
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil || !json.Valid(data) || (resp.StatusCode != 200 && resp.StatusCode != 409 && resp.StatusCode != 422 && resp.StatusCode != 503) {
		writeErr(w, 502, "services_failed", "Ошибка сервиса")
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(resp.StatusCode)
	_, _ = w.Write(data)
}
