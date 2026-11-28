from datetime import datetime, timedelta
from io import BytesIO
from urllib.error import HTTPError

import pytest

from musik.db import ensure_db
from musik.db.schema import connect, utcnow
from musik.db.store import upsert_track
from musik.jobs.queue import claim_next, enqueue_job, finish_job, get_job, list_recent
from musik.jobs.runner import run_one
from musik.lyrics import lrclib, ovh, pipeline
from musik.lyrics.store import LOOKUP_SOURCES, get_lyrics, list_tracks_needing_lyrics, upsert_lyrics
from musik.scanner import pipeline as scanner


@pytest.fixture
def lyrics_track(test_database, tmp_path):
    test_database(tmp_path / "lyrics.db")
    ensure_db()
    track = {"id": 1, "artist": "Artist", "title": "Track"}
    with connect() as conn:
        conn.execute(
            """
            INSERT INTO tracks(id, path, artist, title, created_at, updated_at)
            VALUES (:id, '/music/track.flac', :artist, :title, :now, :now)
            """,
            {**track, "now": utcnow()},
        )
    return track


def test_refresh_uses_ovh_and_preserves_synced_lyrics(monkeypatch, lyrics_track):
    monkeypatch.setattr(pipeline, "fetch_lyrics", lambda **_: None)
    monkeypatch.setattr(pipeline, "fetch_plain_lyrics", lambda **_: "Plain fallback")
    assert pipeline.refresh_track_lyrics(lyrics_track)
    assert get_lyrics(1)["source"] == "lyrics.ovh"
    assert get_lyrics(1)["plain_lyrics"] == "Plain fallback"

    upsert_lyrics(1, plain_lyrics="Verified", synced_lyrics="[00:01.00] Verified")
    assert pipeline.refresh_track_lyrics(lyrics_track)
    assert get_lyrics(1)["synced_lyrics"] == "[00:01.00] Verified"

    monkeypatch.setattr(pipeline, "fetch_plain_lyrics", lambda **_: None)
    assert not pipeline.refresh_track_lyrics(lyrics_track)
    assert get_lyrics(1)["plain_lyrics"] == "Verified"
    upsert_lyrics(1, status="failed")
    assert get_lyrics(1)["status"] == "ready"


def test_batch_retries_legacy_misses_and_pauses_new_misses(monkeypatch, lyrics_track):
    upsert_lyrics(1, status="missing", source="lrclib")
    assert [track["id"] for track in list_tracks_needing_lyrics()] == [1]
    monkeypatch.setattr(pipeline, "fetch_lyrics", lambda **_: None)
    monkeypatch.setattr(pipeline, "fetch_plain_lyrics", lambda **_: None)
    assert pipeline.fetch_library_lyrics(delay_sec=0).missing == 1
    assert get_lyrics(1)["source"] == LOOKUP_SOURCES
    assert list_tracks_needing_lyrics() == []
    assert len(list_tracks_needing_lyrics(force=True)) == 1

    old = (datetime.fromisoformat(utcnow()) - timedelta(days=31)).isoformat()
    with connect() as conn:
        conn.execute("UPDATE lyrics SET updated_at = :old WHERE track_id = 1", {"old": old})
    assert len(list_tracks_needing_lyrics()) == 1


def test_rate_limit_stops_batch_without_trying_second_provider(monkeypatch, lyrics_track):
    monkeypatch.setattr(pipeline, "list_tracks_needing_lyrics", lambda **_: [
        lyrics_track, {**lyrics_track, "id": 2},
    ])

    def rate_limit(**_):
        raise HTTPError("https://lrclib.net/api/search", 429, "rate limit", {}, None)

    monkeypatch.setattr(pipeline, "fetch_lyrics", rate_limit)
    monkeypatch.setattr(pipeline, "fetch_plain_lyrics", lambda **_: pytest.fail("unexpected fallback"))
    assert pipeline.fetch_library_lyrics(delay_sec=0).failed == 1
    assert get_lyrics(1)["status"] == "failed"


def test_lrclib_search_does_not_return_a_different_song(monkeypatch):
    monkeypatch.setattr(lrclib, "_get_json", lambda url: [
        {"artistName": "Other", "trackName": "Track", "syncedLyrics": "[00:00.00] Wrong"}
    ])
    assert lrclib.fetch_lyrics(artist="Artist", title="Track") is None


def test_ovh_encodes_artist_and_title(monkeypatch):
    def open_response(request, *, timeout):
        assert request.full_url == "https://api.lyrics.ovh/v1/AC%2FDC/Song%20%23%201"
        return BytesIO(b'{"lyrics": " Plain text "}')

    monkeypatch.setattr(ovh.urllib.request, "urlopen", open_response)
    assert ovh.fetch_plain_lyrics(artist="AC/DC", title="Song # 1") == "Plain text"


def test_scan_queues_only_new_track_and_worker_stores_lyrics(monkeypatch, tmp_path, test_database):
    test_database(tmp_path / "auto-lyrics.db")
    monkeypatch.setenv("MUSIK_LYRICS_ON_SCAN", "1")
    lib = tmp_path / "music"
    lib.mkdir()
    new_path = lib / "new.wav"
    old_path = lib / "old.wav"
    for path in (new_path, old_path):
        path.write_bytes(b"test file")
    ensure_db()
    old_id = upsert_track({"path": str(old_path.resolve()), "artist": "Artist", "title": "Old"})

    def scan_file(path, *, extract_audio):
        stat = path.stat()
        return "ok", {
            "path": str(path.resolve()), "title": path.stem, "artist": "Artist",
            "album": "Release", "duration": 180,
            "file_mtime": stat.st_mtime, "file_size": stat.st_size,
        }, None

    monkeypatch.setattr(scanner, "_process_one", scan_file)
    scanner.scan_library(lib, extract_audio=False, workers=1)
    scanner.scan_library(lib, extract_audio=False, workers=1)
    jobs = list_recent()
    assert [job["kind"] for job in jobs] == ["lyrics"]
    new_id = jobs[0]["payload"]["track_id"]
    assert new_id != old_id

    scan_job = enqueue_job("scan")
    assert claim_next()["id"] == scan_job["id"]
    finish_job(scan_job["id"])

    def lyrics(**kwargs):
        assert (kwargs["artist"], kwargs["title"], kwargs["album"], kwargs["duration_sec"]) == (
            "Artist", "new", "Release", 180,
        )
        return {"plain_lyrics": "Example text"}

    monkeypatch.setattr(pipeline, "fetch_lyrics", lyrics)
    assert run_one()["result"] == {"track_id": new_id, "status": "ready"}
    assert get_lyrics(new_id)["plain_lyrics"] == "Example text"
    assert get_lyrics(old_id) is None


def test_automatic_lyrics_retries_timeout_once(lyrics_track, monkeypatch):
    job_id = enqueue_job("lyrics", {"track_id": lyrics_track["id"]})["id"]
    monkeypatch.setattr(pipeline, "fetch_lyrics", lambda **_: None)

    def timeout(**kwargs):
        assert kwargs["timeout"] == 10.0
        raise TimeoutError("provider timed out")

    monkeypatch.setattr(pipeline, "fetch_plain_lyrics", timeout)
    assert run_one()["status"] == "pending"
    assert get_job(job_id)["payload"]["retry"] is True
    assert claim_next() is None
    with connect() as conn:
        conn.execute(
            "UPDATE jobs SET updated_at = :past WHERE id = :id",
            {"past": "2000-01-01T00:00:00+00:00", "id": job_id},
        )
    assert run_one()["status"] == "failed"
    assert claim_next() is None
    assert get_lyrics(lyrics_track["id"]) is None
