from datetime import datetime, timedelta
from io import BytesIO
from urllib.error import HTTPError

import pytest

from musik.db import ensure_db
from musik.db.schema import connect, utcnow
from musik.lyrics import lrclib, ovh, pipeline
from musik.lyrics.store import LOOKUP_SOURCES, get_lyrics, list_tracks_needing_lyrics, upsert_lyrics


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
