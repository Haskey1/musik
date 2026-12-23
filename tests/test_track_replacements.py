from __future__ import annotations

import json
import shutil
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


def test_manual_results_and_auto_matching(monkeypatch):
    hit = {"id": "abcdefghijk", "title": "Artist — Song (без цензуры)", "channel": "Label", "duration": 122}
    entries = [hit, hit, dict(hit, id="../bad"), dict(hit, id="12345678901", duration=160),
               dict(hit, id="12345678902", is_live=True), dict(hit, id="12345678903", duration=137)]
    monkeypatch.setattr(replacements, "_youtube", lambda *a, **kw: json.dumps({"entries": entries}))
    assert [r["video_id"] for r in replacements._results("Song", 120, 30, 30)] == ["abcdefghijk", "12345678903"]
    assert replacements._matching_upload(hit, "Artist", "Song", 120)
    assert not replacements._matching_upload(hit, "Other", "Song", 120)
    assert not replacements._matching_upload(entries[-1], "Artist", "Song", 120)


def test_audio_dedup_keeps_short_lyric_change():
    import numpy as np

    original = np.full(80000, 3000, dtype=np.int16)
    assert replacements._same_audio(original, original + 1)
    changed = original.copy()
    changed[6000:6400] = 0
    assert not replacements._same_audio(original, changed)


def test_manual_review_preserves_library_and_rejects_stale_requests(tmp_path, monkeypatch, test_database):
    test_database(tmp_path / "test.sqlite")
    path = (tmp_path / "track.flac").resolve()
    path.write_bytes(b"old")
    monkeypatch.setenv("MUSIK_LIBRARY", str(tmp_path))
    monkeypatch.setenv("MUSIK_DATA_DIR", str(tmp_path / "data"))
    init_db()
    with connect() as db:
        params = {"path": str(path), "stamp": utcnow()}
        track_id = db.execute("""
            INSERT INTO tracks(path, artist, title, duration, created_at, updated_at)
            VALUES (:path, 'Artist', 'Title', 120, :stamp, :stamp) RETURNING id
        """, params).scalar_one()
        db.execute("INSERT INTO censored_tracks(track_id, added_at) VALUES (:id, :stamp)", {**params, "id": track_id})
    monkeypatch.setattr(replacements, "_find_versions", lambda row, folder: [])
    replacements.run_next()

    def state():
        with connect() as db:
            return dict(db.execute("SELECT status, revision, candidates FROM track_replacements").fetchone())

    def download(row, directory, video, used, *, manual):
        assert manual
        directory.mkdir()
        (directory / "source.webm").write_bytes(video.encode())
        if video == "xxxxxxxxxxx":
            return None
        return {"id": 1, "video_id": video, "duration": 120, "title": "Song", "format": "WEBM", "source": "YouTube"}

    monkeypatch.setattr(replacements, "_pcm", lambda file: file.read_bytes())
    monkeypatch.setattr(replacements, "_download", download)
    assert state()["status"] == "not_found"
    request = {"track_id": track_id, "revision": state()["revision"], "action": "add_candidate", "video_id": "abcdefghijk"}
    assert replacements.manual_request(request)[0] == 200
    assert replacements.manual_request(request)[0] == 409
    before = state()
    assert before["status"] == "review"
    request["revision"] = before["revision"]
    assert replacements.manual_request(request)[0] == 422
    request["video_id"] = "xxxxxxxxxxx"
    assert replacements.manual_request(request)[0] == 422
    assert state() == before
    request["video_id"] = "12345678901"
    assert replacements.manual_request(request)[0] == 200
    assert [item["video_id"] for item in json.loads(state()["candidates"])] == ["12345678901", "abcdefghijk"]
    assert path.read_bytes() == b"old"


@pytest.mark.skipif(not shutil.which("ffmpeg") or not shutil.which("ffprobe"), reason="requires FFmpeg")
def test_download_skips_remux_and_builds_manual_preview(tmp_path, monkeypatch):
    def tone(name, frequency):
        path = tmp_path / name
        replacements._run("ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                          f"sine=frequency={frequency}:duration=5", "-c:a", "libopus", str(path))
        return path

    old = tone("old.webm", 600)
    new = tone("new.webm", 900)
    library = tmp_path / "old.opus"
    replacements._run("ffmpeg", "-v", "error", "-i", str(old), "-c:a", "copy", str(library))
    monkeypatch.setattr(replacements, "_catalog_path", lambda path: library)
    videos = ["abcdefghijk", "12345678901"]

    def youtube(*args, **kwargs):
        if "--flat-playlist" in args:
            return json.dumps({"entries": [{"id": video, "duration": 5} for video in videos]})
        if "--skip-download" in args:
            return json.dumps({"title": "Artist - Song", "channel": "Label", "duration": 5})
        target = args[args.index("--output") + 1].replace("%(ext)s", "webm")
        shutil.copyfile(old if args[-1].endswith(videos[0]) else new, target)
        return ""

    monkeypatch.setattr(replacements, "_youtube", youtube)
    row = {"path": str(library), "duration": 5, "title": "Song", "artist": "Artist"}
    folder = tmp_path / "auto"
    candidates = replacements._find_versions(row, folder)
    assert [item["video_id"] for item in candidates] == [videos[1]]
    manual = replacements._download(row, tmp_path / "2", videos[1], [replacements._pcm(library)], manual=True)
    assert manual["channel"] == "Label"
    assert replacements._probe(tmp_path / "2" / "preview.m4a")["duration"] == pytest.approx(5, abs=0.1)
