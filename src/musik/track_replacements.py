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
    if _key(credit.removesuffix(" - Topic")) != _key(artist):
        return False
    expected_title = _key(title)
    return (
        not info.get("is_live") and info.get("live_status") not in {"is_live", "was_live", "is_upcoming"}
        and _key(name) in {expected_title, _key(f"{artist} {title}")}
        and _duration_matches(float(info.get("duration") or 0), duration)
    )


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


def _find_versions(row: dict, folder: Path) -> list[dict]:
    path = _catalog_path(row["path"])
    duration = float(row["duration"] or 0)
    if not row["artist"] or not row["title"] or not 0 < duration <= 1200:
        return []
    folder.mkdir(parents=True, exist_ok=True)
    original_digest = _digest(path)
    (folder / "original.sha256").write_text(original_digest, encoding="ascii")
    used = {original_digest}
    seen = set()
    candidates = []
    download_failed = False
    for query in (f'{row["artist"]} {row["title"]} explicit', f'{row["artist"]} {row["title"]}'):
        info = json.loads(_youtube("--flat-playlist", "-J", f"ytsearch4:{query}"))
        for entry in info.get("entries") or []:
            video = str(entry.get("id") or "")
            if not VIDEO_ID.fullmatch(video) or video in seen:
                continue
            seen.add(video)
            url = f"https://www.youtube.com/watch?v={video}"
            candidate_id = len(candidates) + 1
            directory = folder / str(candidate_id)
            try:
                details = json.loads(_youtube("--skip-download", "-J", url, timeout=30))
                if not _matching_upload(details, row["artist"], row["title"], duration):
                    continue
                directory.mkdir(exist_ok=True)
                _youtube("-f", "bestaudio[acodec=opus]/bestaudio[ext=m4a]", "--max-filesize", "60M",
                         "--output", str(directory / "source.%(ext)s"), url, timeout=75)
                source = next(file for file in directory.glob("source.*") if file.suffix in {".webm", ".m4a", ".opus"})
                checksum = _digest(source)
                actual = _probe(source)["duration"]
                if checksum in used or not _duration_matches(actual, duration):
                    shutil.rmtree(directory)
                    continue
                _run("ffmpeg", "-nostdin", "-v", "error", "-i", str(source), "-map", "0:a:0",
                     "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart",
                     str(directory / "preview.m4a"))
                used.add(checksum)
                candidates.append({
                    "id": candidate_id, "title": str(details.get("title") or row["title"])[:160],
                    "source": "YouTube", "format": source.suffix[1:].upper(), "duration": actual,
                })
                if len(candidates) == MAX_CANDIDATES:
                    return candidates
            except (OSError, ValueError, KeyError, IndexError, StopIteration, subprocess.SubprocessError):
                download_failed = True
                if directory.exists():
                    shutil.rmtree(directory)
    if not candidates and download_failed:
        raise OSError("candidate download failed")
    return candidates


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
    source = next(file for file in directory.glob("source.*") if file.suffix in {".webm", ".m4a", ".opus"})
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
