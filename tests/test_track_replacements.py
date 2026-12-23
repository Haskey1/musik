from __future__ import annotations

import json
from pathlib import Path

import pytest

from musik import track_replacements as replacements
from musik.db.schema import connect, init_db, utcnow


def test_approved_replacement_keeps_catalog_identity_and_user_data(tmp_path, monkeypatch, test_database):
    test_database(tmp_path / "test.sqlite")
    library = tmp_path / "music"
    library.mkdir()
    path = (library / "track.flac").resolve()
    path.write_bytes(b"old audio")
    data = tmp_path / "data"
    monkeypatch.setenv("MUSIK_LIBRARY", str(library))
    monkeypatch.setenv("MUSIK_DATA_DIR", str(data))
    monkeypatch.setenv("MUSIK_EMBEDDINGS_CACHE", str(data / "embeddings"))
    monkeypatch.setenv("MUSIK_ARTWORK_CACHE", str(data / "artwork"))
    init_db()
    with connect() as db:
        seed = {"path": str(path), "stamp": utcnow(), "profile": db.profile_id}
        track_id = db.execute("""
            INSERT INTO tracks(path, artist, title, duration, created_at, updated_at)
            VALUES (:path, 'Artist', 'Title', 180, :stamp, :stamp) RETURNING id
        """, seed).scalar_one()
        seed["id"] = track_id
        db.execute("INSERT INTO censored_tracks(track_id, added_at) VALUES (:id, :stamp)", seed)
        db.execute("INSERT INTO favorites(profile_id, track_id, added_at) VALUES (:profile, :id, :stamp)", seed)
        db.execute("""
            INSERT INTO listening_history(profile_id, track_id, ts, action)
            VALUES (:profile, :id, :stamp, 'track_end')
        """, seed)

    def find(row, folder):
        assert row["track_id"] == track_id
        candidate = folder / "1"
        candidate.mkdir(parents=True)
        (candidate / "source.webm").write_bytes(b"new audio")
        (folder / "original.sha256").write_text(replacements._digest(path), encoding="ascii")
        return [{"id": 1, "title": "Title", "duration": 180, "source": "test", "format": "WEBM"}]

    def render(*command, timeout):
        assert command[0] == "ffmpeg"
        Path(command[-1]).write_bytes(b"new audio")

    monkeypatch.setattr(replacements, "_find_versions", find)
    monkeypatch.setattr(replacements, "_run", render)
    monkeypatch.setattr(replacements, "_probe", lambda path: {
        "duration": 180, "bitrate": 150_000, "sample_rate": 44100, "channels": 2,
    })
    replacements.run_next()
    replacements.run_next()
    assert path.read_bytes() == b"old audio"
    with connect() as db:
        queued = db.execute("SELECT status, revision, candidates FROM track_replacements").fetchone()
        assert queued["status"] == "review"
        assert len(json.loads(queued["candidates"])) == 1
        db.execute("UPDATE track_replacements SET status = 'applying', selected = 1")
    replacements.run_next()
    replacements.run_next()

    assert path.read_bytes() == b"new audio"
    backup = data / "track-replacements" / str(track_id) / queued["revision"] / "original.flac"
    assert backup.read_bytes() == b"old audio"
    with connect() as db:
        assert db.execute("SELECT id FROM tracks WHERE path = :path", seed).scalar_one() == track_id
        assert db.execute("SELECT track_id FROM favorites WHERE profile_id = :profile", seed).scalar_one() == track_id
        assert db.execute("SELECT track_id FROM listening_history WHERE profile_id = :profile", seed).scalar_one() == track_id
        assert db.execute("SELECT count(*) FROM censored_tracks").scalar_one() == 0
        assert db.execute("SELECT status FROM track_replacements").scalar_one() == "replaced"
        assert db.execute("SELECT count(*) FROM jobs WHERE kind = 'full_rescan'").scalar_one() == 1


def test_replacement_does_not_overwrite_a_file_changed_during_review(tmp_path, monkeypatch):
    source = tmp_path / "song.flac"
    source.write_bytes(b"edited externally")
    folder = tmp_path / "review"
    folder.mkdir()
    (folder / "original.sha256").write_text("different original", encoding="ascii")
    monkeypatch.setattr(replacements, "_catalog_path", lambda path: source)

    with pytest.raises(ValueError, match="changed after"):
        replacements._apply({"path": str(source), "selected": 1}, folder)

    assert source.read_bytes() == b"edited externally"
