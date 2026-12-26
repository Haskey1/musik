"""Local read-only iOS design fixture. No credentials, real catalog or audio."""
import json
import struct
import zlib
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def artwork():
    def chunk(key, data):
        return struct.pack(">I", len(data)) + key + data + struct.pack(">I", zlib.crc32(key + data))

    header = struct.pack(">IIBBBBB", 96, 96, 8, 2, 0, 0, 0)
    rows = b"".join(
        b"\0" + b"\xdd\x21\x33" * (30 + y // 2) + b"\x26\x40\xce" * (66 - y // 2)
        for y in range(96)
    )
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


cover = artwork()
tracks = [
    dict(id=i, title="Проверка длинного названия песни в две строки" if i == 1 else f"Трек {i}",
         artist="Линии", album="Горизонт", duration=210, artwork=f"/api/artwork/{i}")
    for i in range(1, 10)
]
data = {
    "/api/year-recap/availability": dict(available=True, year=2026),
    "/api/auth/me": dict(ok=True, auth_enabled=False),
    "/api/now": dict(current=tracks[0], session_id="qa", queue=[
        dict(track_id=t["id"], title=t["title"], artist=t["artist"]) for t in tracks[1:]]),
    "/api/library": tracks,
    "/api/artists": dict(artists=[dict(artist="Линии", tracks=9, cover_track_id=1)]),
    "/api/albums": dict(albums=[dict(album="Горизонт", artist="Линии", tracks=9, cover_track_id=1)]),
    "/api/discover/morning": dict(date=str(datetime.now(timezone(timedelta(hours=3))).date()), tracks=tracks),
    "/api/favorites": dict(tracks=[]),
    "/api/profile": dict(maturity="ready"),
    "/api/mixes": dict(mixes=[
        dict(kind=k, title=t, tracks=9, ready=True, cover_track_id=1)
        for k, t in [("fresh", "На сегодня"), ("weekday_monday", "Понедельник")]]),
}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.partition("?")[0]
        if path.startswith("/api/stream/"):
            self.send_error(404)
            return
        image = path.startswith("/api/artwork/")
        body = cover if image else json.dumps(data.get(path, {})).encode()
        self.send_response(200)
        self.send_header("Content-Type", "image/png" if image else "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 19877), Handler).serve_forever()
