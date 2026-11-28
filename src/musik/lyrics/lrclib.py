"""Fetch lyrics from LRCLIB (https://lrclib.net)."""

from __future__ import annotations

import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

LRCLIB_BASE = "https://lrclib.net/api"
USER_AGENT = "musik/0.1.0 (self-hosted; https://lrclib.net)"


def _get_json(url: str, *, timeout: float = 8.0) -> Any:
    req = urllib.request.Request(
        url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        import json

        return json.loads(resp.read().decode("utf-8"))


def fetch_lyrics(
    *,
    artist: str,
    title: str,
    album: str = "",
    duration_sec: float | None = None,
    delay_sec: float = 0.7,
) -> dict[str, Any] | None:
    artist = (artist or "").strip()
    title = (title or "").strip()
    if not artist or not title:
        return None

    if duration_sec and duration_sec > 0:
        q = urllib.parse.urlencode(
            {
                "artist_name": artist,
                "track_name": title,
                "album_name": album or title,
                "duration": int(round(duration_sec)),
            }
        )
        try:
            hit = _normalize(_get_json(f"{LRCLIB_BASE}/get?{q}"))
            if hit is not None:
                return hit
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
        throttle(delay_sec)

    q = urllib.parse.urlencode({"track_name": title, "artist_name": artist})
    try:
        results = _get_json(f"{LRCLIB_BASE}/search?{q}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        return None
    if not isinstance(results, list):
        return None
    matches = [
        row for row in results
        if isinstance(row, dict)
        and _name(row.get("artistName")) == _name(artist)
        and _name(row.get("trackName")) == _name(title)
        and _normalize(row) is not None
    ]
    if not matches:
        return None
    return _normalize(_pick_best(matches, duration_sec=duration_sec))


def _name(value: Any) -> str:
    return " ".join(str(value or "").casefold().split())


def _normalize(data: dict[str, Any] | None) -> dict[str, Any] | None:
    if not isinstance(data, dict):
        return None
    plain = (data.get("plainLyrics") or "").strip()
    synced = (data.get("syncedLyrics") or "").strip()
    instrumental = bool(data.get("instrumental"))
    if not plain and not synced and not instrumental:
        return None
    return {
        "plain_lyrics": plain,
        "synced_lyrics": synced,
        "instrumental": instrumental,
        "source": "lrclib",
        "source_id": str(data.get("id") or ""),
    }


def _pick_best(
    results: list[dict[str, Any]],
    *,
    duration_sec: float | None,
) -> dict[str, Any]:
    def score(r: dict[str, Any]) -> float:
        s = 0.0
        if duration_sec and r.get("duration"):
            diff = abs(float(r["duration"]) - float(duration_sec))
            if diff <= 2:
                s += 5
            elif diff <= 5:
                s += 2
        if r.get("syncedLyrics"):
            s += 0.5
        if r.get("plainLyrics"):
            s += 0.5
        return s

    return max(results, key=score)


def throttle(sec: float = 0.35) -> None:
    time.sleep(sec)
