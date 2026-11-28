"""Persist lyrics in the library database."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Any

from musik.db.schema import connect, utcnow

LOOKUP_SOURCES = "lrclib+lyrics.ovh"
MISS_RETRY_DAYS = 30


def get_lyrics(track_id: int) -> dict[str, Any] | None:
    with connect() as conn:
        row = conn.execute(
            """
            SELECT track_id, plain_lyrics, synced_lyrics, source, source_id,
                   instrumental, status, error, updated_at
            FROM lyrics WHERE track_id = :track_id
            """,
            {"track_id": track_id},
        ).fetchone()
    return dict(row) if row else None


def upsert_lyrics(
    track_id: int,
    *,
    plain_lyrics: str = "",
    synced_lyrics: str = "",
    source: str = "lrclib",
    source_id: str = "",
    instrumental: bool = False,
    status: str = "ready",
    error: str | None = None,
) -> None:
    now = utcnow()
    with connect() as conn:
        conn.execute(
            """
            INSERT INTO lyrics (
                track_id, plain_lyrics, synced_lyrics, source, source_id,
                instrumental, status, error, updated_at
            ) VALUES (
                :track_id, :plain_lyrics, :synced_lyrics, :source, :source_id,
                :instrumental, :status, :error, :now
            )
            ON CONFLICT(track_id) DO UPDATE SET
                plain_lyrics = excluded.plain_lyrics,
                synced_lyrics = excluded.synced_lyrics,
                source = excluded.source,
                source_id = excluded.source_id,
                instrumental = excluded.instrumental,
                status = excluded.status,
                error = excluded.error,
                updated_at = excluded.updated_at
            WHERE lyrics.status != 'ready' OR (
                excluded.status = 'ready'
                AND (lyrics.synced_lyrics = '' OR excluded.synced_lyrics != '')
                AND (lyrics.plain_lyrics = '' OR excluded.plain_lyrics != '' OR excluded.synced_lyrics != '')
            )
            """,
            {
                "track_id": track_id, "plain_lyrics": plain_lyrics, "synced_lyrics": synced_lyrics,
                "source": source, "source_id": source_id, "instrumental": 1 if instrumental else 0,
                "status": status, "error": error, "now": now,
            },
        )


def list_tracks_needing_lyrics(
    *, limit: int | None = None, force: bool = False, track_id: int | None = None
) -> list[dict[str, Any]]:
    sql = """
        SELECT t.id, t.artist, t.title, t.album, t.duration
        FROM tracks t
        LEFT JOIN lyrics l ON l.track_id = t.id
        WHERE t.is_active = 1 AND COALESCE(t.is_duplicate_of, 0) = 0
    """
    params: dict[str, Any] = {}
    if track_id is not None:
        sql += " AND t.id = :track_id"
        params["track_id"] = track_id
    if not force:
        params["sources"] = LOOKUP_SOURCES
        params["cutoff"] = (datetime.now(timezone.utc) - timedelta(days=MISS_RETRY_DAYS)).isoformat()
        sql += """
        AND (
            l.track_id IS NULL OR l.status IN ('pending', 'failed')
            OR (l.status = 'missing' AND (
                COALESCE(l.source, '') != :sources OR l.updated_at < :cutoff
            ))
        )
        """
    sql += " ORDER BY t.id"
    if limit is not None:
        sql += " LIMIT :limit"
        params["limit"] = max(0, int(limit))
    with connect() as conn:
        rows = conn.execute(sql, params).fetchall()
    return [dict(r) for r in rows]
