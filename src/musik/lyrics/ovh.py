"""Look up plain lyrics at lyrics.ovh."""

import json
import urllib.error
import urllib.parse
import urllib.request


def fetch_plain_lyrics(*, artist: str, title: str, timeout: float = 5.0) -> str | None:
    path = "/".join(urllib.parse.quote(part, safe="") for part in (artist, title))
    request = urllib.request.Request(
        f"https://api.lyrics.ovh/v1/{path}",
        headers={"User-Agent": "musik/0.1.0 (self-hosted)", "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = json.load(response)
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        return None

    lyrics = payload.get("lyrics") if isinstance(payload, dict) else None
    if isinstance(lyrics, str):
        return lyrics.strip() or None
    return None
