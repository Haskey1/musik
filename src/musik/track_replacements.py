"""Discover candidate recordings and publish an approved version at the same catalog path."""

from __future__ import annotations

import hashlib
import json
import logging
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
from pathlib import Path
from uuid import uuid4

from musik.config import get_settings
from musik.db.schema import connect, utcnow

log = logging.getLogger(__name__)
SEARCH_LEASE = 35 * 60
MAX_CANDIDATES = 3
FORMATS = {
    ".flac": ("flac", "flac"), ".mp3": ("mp3", "libmp3lame"),
    ".m4a": ("ipod", "aac"), ".wav": ("wav", "pcm_s24le"),
    ".opus": ("opus", "libopus"), ".ogg": ("ogg", "libvorbis"),
}
VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}\Z")


def _run(*args: str, timeout: int = 45) -> str:
    result = subprocess.run(
        args, check=True, capture_output=True, encoding="utf-8", errors="replace", timeout=timeout,
    )
    return result.stdout


def _youtube(*args: str, timeout: int = 45) -> str:
    return _run(sys.executable, "-m", "yt_dlp", "--ignore-config", "--js-runtimes", "node",
                "--socket-timeout", "8", "--retries", "1", "--no-playlist", *args, timeout=timeout)


def _key(value: str) -> str:
    return " ".join(re.findall(r"[^\W_]+", unicodedata.normalize("NFKC", value).casefold()))


def _duration_matches(actual: float, expected: float) -> bool:
    return math.isfinite(actual) and 0 < actual <= 1200 and abs(actual - expected) <= 5


def _matching_upload(info: dict, artist: str, title: str, duration: float) -> bool:
    credit = str(info.get("artist") or info.get("channel") or info.get("uploader") or "")
    name = str(info.get("track") or info.get("title") or "")
    name = re.sub(r"\s*[\[(](?:explicit|official audio|album version|uncensored)[\])]\s*$",
                  "", name, flags=re.IGNORECASE)
    name = re.sub(r"\s*[\[(](?:без цензуры|official video|lyrics|аудио|original)[\])]\s*$",
                  "", name, flags=re.IGNORECASE)
    credit = _key(credit.removesuffix(" - Topic"))
    primary = _key(re.split(r",| & | feat\.? ", artist, flags=re.I)[0])
    credited = {_key(artist), primary} - {""}
    return (
        _available(info) and bool(_key(title))
        and ((_key(name) == _key(title) and credit in credited)
             or any(_key(name) == f"{artist_name} {_key(title)}" for artist_name in credited))
        and _duration_matches(float(info.get("duration") or 0), duration)
    )


def _available(info: dict) -> bool:
    return not info.get("is_live") and info.get("live_status") not in {"is_live", "was_live", "is_upcoming"}


def _probe(path: Path) -> dict:
    info = json.loads(_run(
        "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_streams", "-show_format",
        "-of", "json", str(path),
    ))
    stream = info["streams"][0]
    container = info["format"]
    return {
        "duration": float(container["duration"]),
        "bitrate": int(container.get("bit_rate") or 0),
        "sample_rate": int(stream["sample_rate"]),
        "channels": int(stream["channels"]),
    }


def _digest(path: Path) -> str:
    with path.open("rb") as audio:
        return hashlib.file_digest(audio, "sha256").hexdigest()


def _catalog_path(raw_path: str) -> Path:
    path = Path(raw_path)
    if not path.is_absolute() or path.resolve(strict=True) != path:
        raise ValueError("track path is not a canonical library file")
    if not path.is_relative_to(get_settings().library.resolve()) or path.suffix.lower() not in FORMATS:
        raise ValueError("track is outside the supported library")
    return path


def _pcm(path: Path):
    import numpy as np

    raw = subprocess.run(
        ["ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-map", "0:a:0",
         "-t", "1201", "-ac", "1", "-ar", "8000", "-f", "s16le", "-"],
        check=True, capture_output=True, timeout=40,
    ).stdout
    if not raw:
        raise ValueError("empty audio")
    return np.frombuffer(raw, dtype="<i2")


def _same_audio(left, right) -> bool:
    # Check every 100 ms separately. A short changed lyric must survive deduplication.
    import numpy as np

    if abs(len(left) - len(right)) > 400:
        return False
    size = min(len(left), len(right))
    for start in range(0, size, 80000):
        a, b = (np.array(x[start:min(start + 80000, size)], dtype=np.float32) for x in (left, right))
        blocks = np.arange(0, len(a), 800)
        error = np.add.reduceat((a - b) ** 2, blocks)
        energy = np.add.reduceat(a * a + b * b, blocks)
        if np.any(error > 0.002 * energy + 800 * 16):
            return False
    return True


def _results(query: str, duration: float, limit: int, tolerance: float) -> list[dict]:
    info = json.loads(_youtube("--flat-playlist", "-J", f"ytsearch{limit}:{query}", timeout=20))
    hits = {}
    for entry in info.get("entries") or []:
        if not entry or not _available(entry):
            continue
        video = str(entry.get("id") or "")
        seconds = float(entry.get("duration") or 0)
        if not VIDEO_ID.fullmatch(video) or not 0 < seconds <= 1200 or abs(seconds - duration) > tolerance:
            continue
        hits[video] = {
            "video_id": video, "title": str(entry.get("title") or video)[:160],
            "channel": str(entry.get("channel") or entry.get("uploader") or "")[:100],
            "duration": seconds,
        }
    return list(hits.values())


def _source(directory: Path) -> Path:
    return next(file for file in directory.glob("source.*") if file.suffix in {".webm", ".m4a", ".opus"})


def _download(row: dict, directory: Path, video: str, used: list, *, manual: bool) -> dict | None:
    url = f"https://www.youtube.com/watch?v={video}"
    details = json.loads(_youtube("--skip-download", "-J", url, timeout=25))
    duration = float(row["duration"])
    if manual:
        seconds = float(details.get("duration") or 0)
        if not _available(details) or not 0 < seconds <= 1200 or abs(seconds - duration) > 30:
            return None
    elif not _matching_upload(details, row["artist"], row["title"], duration):
        return None
    directory.mkdir()
    _youtube("-f", "bestaudio[acodec=opus]/bestaudio[ext=m4a]", "--max-filesize", "60M",
             "--output", str(directory / "source.%(ext)s"), url, timeout=65)
    source = _source(directory)
    actual = _probe(source)["duration"]
    if not 0 < actual <= 1200 or abs(actual - duration) > (30 if manual else 5):
        return None
    audio = _pcm(source)
    if any(_same_audio(previous, audio) for previous in used):
        return None
    _run("ffmpeg", "-nostdin", "-v", "error", "-i", str(source), "-map", "0:a:0",
         "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", str(directory / "preview.m4a"))
    used.append(audio)
    return {
        "id": int(directory.name), "title": str(details.get("title") or row["title"])[:160],
        "source": "YouTube", "format": source.suffix[1:].upper(), "duration": actual,
        "channel": str(details.get("channel") or details.get("uploader") or "")[:100], "video_id": video,
    }


def _find_versions(row: dict, folder: Path) -> list[dict]:
    path = _catalog_path(row["path"])
    duration = float(row["duration"] or 0)
    if not row["artist"] or not row["title"] or not 0 < duration <= 1200:
        return []
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "original.sha256").write_text(_digest(path), encoding="ascii")
    used = [_pcm(path)]
    seen = set()
    candidates = []
    failed = False
    base = f'{row["artist"]} {row["title"]}'
    for query in (base + " без цензуры", base + " explicit", base):
        try:
            hits = _results(query, duration, 12, 6)
        except (OSError, ValueError, subprocess.SubprocessError):
            failed = True
            continue
        for hit in hits:
            video = hit["video_id"]
            if video in seen or len(seen) >= 12:
                continue
            seen.add(video)
            directory = folder / str(len(candidates) + 1)
            try:
                candidate = _download(row, directory, video, used, manual=False)
                if candidate:
                    candidates.append(candidate)
                    if len(candidates) == MAX_CANDIDATES:
                        return candidates
                    continue
            except (OSError, ValueError, KeyError, IndexError, StopIteration, subprocess.SubprocessError):
                failed = True
            shutil.rmtree(directory, ignore_errors=True)
    if not candidates and failed:
        raise OSError("candidate download failed")
    return candidates


_manual_slot = threading.BoundedSemaphore(2)


def manual_request(body: dict) -> tuple[int, dict]:
    track_id, revision = body.get("track_id"), body.get("revision")
    if type(track_id) is not int or not re.fullmatch("[0-9a-f]{32}", str(revision)):
        return 400, {}
    with connect() as db:
        row = db.execute("""
            SELECT r.track_id, r.mark, r.status, r.revision, r.candidates, t.path, t.duration, t.title
            FROM track_replacements r JOIN tracks t ON t.id = r.track_id
            JOIN censored_tracks c ON c.track_id = r.track_id AND c.added_at = r.mark
            WHERE t.is_active = 1 AND r.track_id = :id AND r.revision = :revision
            AND r.status IN ('review', 'not_found', 'search_failed', 'rejected', 'apply_failed')
        """, {"id": track_id, "revision": revision}).fetchone()
    if not row:
        return 409, {}
    if not _manual_slot.acquire(blocking=False):
        return 429, {}
    try:
        if body.get("action") == "search":
            query = str(body.get("query") or "").strip()
            if not 1 <= len(query) <= 180:
                return 400, {}
            return 200, {"results": _results(query, float(row["duration"]), 30, 30)}
        video = str(body.get("video_id") or "")
        if body.get("action") != "add_candidate" or not VIDEO_ID.fullmatch(video):
            return 400, {}
        return _manual_candidate(dict(row), video)
    except Exception as exc:
        log.warning("manual replacement lookup failed (%s)", type(exc).__name__)
        return 502, {}
    finally:
        _manual_slot.release()


def _manual_candidate(row: dict, video: str) -> tuple[int, dict]:
    path = _catalog_path(row["path"])
    original = _digest(path)
    root = get_settings().data_dir / "track-replacements" / str(row["track_id"])
    old = root / row["revision"]
    previous = json.loads(row["candidates"]) if row["status"] == "review" else []
    if any(item.get("video_id") == video for item in previous):
        return 422, {}
    if previous and (old / "original.sha256").read_text(encoding="ascii") != original:
        return 409, {}
    revision = uuid4().hex
    folder = root / revision
    folder.mkdir(parents=True)
    published = False
    try:
        (folder / "original.sha256").write_text(original, encoding="ascii")
        used = [_pcm(path)] + [_pcm(_source(old / str(item["id"]))) for item in previous]
        candidate = _download(row, folder / "1", video, used, manual=True)
        if not candidate:
            return 422, {}
        candidates = [candidate]
        for item in previous[:MAX_CANDIDATES - 1]:
            new_id = len(candidates) + 1
            shutil.copytree(old / str(item["id"]), folder / str(new_id))
            candidates.append({**item, "id": new_id})
        if _digest(path) != original:
            return 409, {}
        with connect() as db:
            changed = db.execute("""
                UPDATE track_replacements SET status = 'review', revision = :new_revision, selected = NULL,
                    candidates = :results, updated_at = :stamp, lease_until = 0
                WHERE track_id = :track_id AND mark = :mark AND revision = :revision AND status = :status
                AND EXISTS (SELECT 1 FROM censored_tracks WHERE track_id = :track_id AND added_at = :mark)
            """, {**row, "new_revision": revision, "results": json.dumps(candidates), "stamp": utcnow()})
        published = changed.rowcount == 1
        if not published:
            return 409, {}
        _remove_candidates(old)
        return 200, {"ok": True}
    finally:
        if not published:
            shutil.rmtree(folder, ignore_errors=True)


def _sync_file(path: Path) -> None:
    with path.open("rb+") as file:
        os.fsync(file.fileno())


def _apply(row: dict, folder: Path) -> dict:
    path = _catalog_path(row["path"])
    directory = folder / str(row["selected"])
    original_digest = (folder / "original.sha256").read_text(encoding="ascii")
    journal = directory / "published.sha256"
    current = _digest(path)
    if journal.exists() and current == journal.read_text(encoding="ascii"):
        return _probe(path)
    if current != original_digest:
        raise ValueError("the current file changed after the search")
    source = _source(directory)
    codec_container, codec = FORMATS[path.suffix.lower()]
    # Keep the library path and container so the scanner keeps the same logical track.
    # The hidden directory is on the same filesystem and excluded from scanning.
    with tempfile.TemporaryDirectory(prefix=".musik-replacement-", dir=path.parent) as temp:
        prepared = Path(temp) / path.name
        picture = ["-map", "1:v?", "-c:v", "copy"] if path.suffix.lower() in {".flac", ".mp3", ".m4a"} else []
        _run("ffmpeg", "-nostdin", "-v", "error", "-i", str(source), "-i", str(path),
             "-map", "0:a:0", *picture, "-map_metadata", "1", "-c:a", codec,
             "-f", codec_container, str(prepared), timeout=80)
        new_audio = _probe(prepared)
        if not _duration_matches(new_audio["duration"], _probe(source)["duration"]):
            raise ValueError("prepared audio is incomplete")
        shutil.copymode(path, prepared)
        _sync_file(prepared)
        backup = folder / f"original{path.suffix.lower()}"
        if not backup.exists() or _digest(backup) != original_digest:
            shutil.copy2(path, backup)
            _sync_file(backup)
        journal.write_text(_digest(prepared), encoding="ascii")
        _sync_file(journal)
        if _digest(path) != original_digest:
            raise ValueError("the current file changed during preparation")
        # Mobile caches check the source modification time. Stamp the file at
        # publication, after encoding and backing up the previous version.
        os.utime(prepared, None)
        os.replace(prepared, path)
    return new_audio


def _claim() -> dict | None:
    now = int(time.time())
    with connect() as db:
        db.execute("""
            INSERT INTO track_replacements(track_id, mark, status, updated_at)
            SELECT c.track_id, c.added_at, 'queued', :stamp FROM censored_tracks c
            JOIN tracks t ON t.id = c.track_id WHERE t.is_active = 1
            ON CONFLICT(track_id) DO UPDATE SET mark = excluded.mark, status = 'queued',
                selected = NULL, revision = '', candidates = '[]', lease_until = 0, updated_at = excluded.updated_at
            WHERE track_replacements.mark <> excluded.mark AND track_replacements.status <> 'applying'
        """, {"stamp": utcnow()})
        row = db.execute("""
            SELECT r.track_id, r.mark, r.status, r.revision, r.selected, r.lease_until,
                   t.path, t.artist, t.title, t.duration
            FROM track_replacements r JOIN tracks t ON t.id = r.track_id
            LEFT JOIN censored_tracks c ON c.track_id = r.track_id AND c.added_at = r.mark
            WHERE t.is_active = 1 AND r.lease_until < :now
              AND r.status IN ('queued', 'searching', 'applying')
              AND (r.status = 'applying' OR c.track_id IS NOT NULL)
            ORDER BY CASE WHEN r.status = 'applying' THEN 0 ELSE 1 END, r.updated_at
            LIMIT 1
        """, {"now": now}).fetchone()
        if row is None:
            return None
        work = dict(row)
        applying = row["status"] == "applying"
        work.update({
            "next_status": "applying" if applying else "searching",
            "next_revision": row["revision"] if applying else uuid4().hex,
            "lease": now + SEARCH_LEASE,
        })
        claimed = db.execute("""
            UPDATE track_replacements SET status = :next_status, revision = :next_revision, lease_until = :lease
            WHERE track_id = :track_id AND mark = :mark AND status = :status AND lease_until = :lease_until
        """, work)
        return work if claimed.rowcount else None


def run_next() -> None:
    work = _claim()
    if work is None:
        return
    track_id = work["track_id"]
    directory = get_settings().data_dir / "track-replacements" / str(track_id)
    folder = directory / work["next_revision"]
    applying = work["next_status"] == "applying"
    if not applying and work["revision"]:
        _remove_candidates(directory / work["revision"])
    candidates = []
    try:
        if applying:
            audio = _apply(work, folder)
            status = "replaced"
        else:
            candidates = _find_versions(work, folder)
            status = "review" if candidates else "not_found"
    except Exception as exc:
        log.warning("track replacement %s failed (%s)", track_id, type(exc).__name__)
        status = "apply_failed" if applying else "search_failed"

    with connect() as db:
        params = {**work, "result": status, "stamp": utcnow(), "results": json.dumps(candidates)}
        updated = db.execute("""
            UPDATE track_replacements SET status = :result, lease_until = 0, updated_at = :stamp,
                candidates = CASE WHEN :next_status = 'searching' THEN :results ELSE candidates END
            WHERE track_id = :track_id AND mark = :mark AND revision = :next_revision AND lease_until = :lease
              AND (:next_status = 'applying' OR EXISTS (
                  SELECT 1 FROM censored_tracks c WHERE c.track_id = :track_id AND c.added_at = :mark
              ))
        """, params)
        if status == "replaced" and updated.rowcount:
            db.execute("""
                UPDATE tracks SET duration = :duration, bitrate = :bitrate, sample_rate = :sample_rate,
                    channels = :channels, file_mtime = NULL, fingerprint = NULL, lufs = NULL, updated_at = :stamp
                WHERE id = :track_id AND path = :path
            """, {**params, **audio})
            db.execute("UPDATE features SET status = 'pending' WHERE track_id = :track_id", params)
            db.execute("DELETE FROM censored_tracks WHERE track_id = :track_id AND added_at = :mark", params)
            db.execute("""
                INSERT INTO jobs(kind, status, payload_json, created_at, updated_at)
                VALUES ('full_rescan', 'pending', '{}', :stamp, :stamp)
            """, params)
    if status == "replaced" or (not applying and updated.rowcount == 0):
        _remove_candidates(folder)


def _remove_candidates(folder: Path) -> None:
    for candidate_id in range(1, MAX_CANDIDATES + 1):
        candidate = folder / str(candidate_id)
        if candidate.is_dir():
            shutil.rmtree(candidate, ignore_errors=True)


def poll(stop: threading.Event, interval: float) -> None:
    while not stop.is_set():
        try:
            run_next()
        except Exception:
            log.exception("track replacement queue failed")
        stop.wait(interval)
