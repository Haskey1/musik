"""Batch lyrics fetch for the library."""

from __future__ import annotations

import logging
from urllib.error import HTTPError
from dataclasses import dataclass, field
from typing import Any, Callable

from rich.console import Console
from rich.progress import Progress

from musik.lyrics.lrclib import fetch_lyrics, throttle
from musik.lyrics.ovh import fetch_plain_lyrics
from musik.lyrics.store import LOOKUP_SOURCES, list_tracks_needing_lyrics, upsert_lyrics

logger = logging.getLogger(__name__)
console = Console()


@dataclass
class LyricsResult:
    total: int = 0
    found: int = 0
    missing: int = 0
    failed: int = 0
    errors: list[str] = field(default_factory=list)


def refresh_track_lyrics(
    track: dict[str, Any], *, delay_sec: float = 0.7, fallback_timeout: float = 5.0
) -> bool:
    track_id = int(track["id"])
    artist = (track.get("artist") or "").strip()
    title = (track.get("title") or "").strip()
    if not artist or not title:
        upsert_lyrics(track_id, status="missing", source=LOOKUP_SOURCES, error="missing artist or title")
        return False

    lrclib_error = None
    try:
        hit = fetch_lyrics(
            artist=artist,
            title=title,
            album=track.get("album") or "",
            duration_sec=track.get("duration"),
            delay_sec=delay_sec,
        )
    except (OSError, ValueError) as error:
        if isinstance(error, HTTPError) and error.code == 429:
            raise
        lrclib_error = error
        hit = None

    if hit is not None:
        upsert_lyrics(track_id, **hit)
        return True
    plain = fetch_plain_lyrics(artist=artist, title=title, timeout=fallback_timeout)
    if plain:
        upsert_lyrics(track_id, plain_lyrics=plain, source="lyrics.ovh")
        return True
    if lrclib_error is not None:
        raise lrclib_error
    upsert_lyrics(track_id, status="missing", source=LOOKUP_SOURCES, error="not found")
    return False


def fetch_library_lyrics(
    *,
    limit: int | None = None,
    force: bool = False,
    delay_sec: float = 0.7,
    on_progress: Callable[[dict[str, Any]], None] | None = None,
) -> LyricsResult:
    tracks = list_tracks_needing_lyrics(limit=limit, force=force)
    result = LyricsResult(total=len(tracks))
    if not tracks:
        console.print("[yellow]Нечего качать — тексты уже есть или библиотека пуста.[/yellow]")
        return result

    with Progress(console=console) as progress:
        task = progress.add_task("Lyrics", total=len(tracks))
        for i, t in enumerate(tracks, start=1):
            tid = int(t["id"])
            try:
                if refresh_track_lyrics(t, delay_sec=delay_sec):
                    result.found += 1
                else:
                    result.missing += 1
            except Exception as e:
                logger.exception("lyrics failed track_id=%s", tid)
                upsert_lyrics(tid, status="failed", source=LOOKUP_SOURCES, error=str(e)[:500])
                result.failed += 1
                result.errors.append(f"{tid}: {e}")
                if isinstance(e, HTTPError) and e.code == 429:
                    console.print("[yellow]Источник ограничил запросы. Пакетное обновление остановлено.[/yellow]")
                    break

            if on_progress is not None:
                on_progress(
                    {
                        "phase": "lyrics",
                        "done": i,
                        "total": len(tracks),
                        "pct": round(100.0 * i / len(tracks), 1),
                        "message": (
                            f"lyrics {i}/{len(tracks)} · "
                            f"found={result.found} missing={result.missing} fail={result.failed}"
                        ),
                    }
                )
            progress.update(
                task,
                advance=1,
                description=f"Lyrics · found={result.found} miss={result.missing}",
            )
            throttle(delay_sec)

    return result
