"""Cinera's authenticated HTTP gateway."""

import csv
import hashlib
import json
import logging
import math
import os
import re
import sqlite3
import threading
import time
from collections import deque
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

from . import playnow
from .db import Store, timestamp
from .handoff import Handoff
from .importers import SOURCES, import_history
from .integrations import APIError, Services, advance_tv_queues, grouped_tv_queues, watchlist_media_id
from .playback_profile import plan_playback
from .recommendations import recommend
from .release_scorer import PRESETS, score_release
from .tmdb import TMDB

MAX_BODY_BYTES = 32 * 1024 * 1024
VERSION = "0.2.0"


class CineraServer(ThreadingHTTPServer):
    def __init__(self, address, store: Store, *, services=None, token_validator=None, fetcher=None):
        self.store = store
        self.services = services if services is not None else Services()
        self.token_validator = token_validator if token_validator is not None else self.services.validate_token
        self.tmdb = TMDB(
            os.environ.get("TMDB_API_KEY", ""),
            store,
            seerr_url=os.environ.get("SEERR_URL", ""),
            seerr_api_key=os.environ.get("SEERR_API_KEY", ""),
        )
        self.fetcher = fetcher if fetcher is not None else self.tmdb
        self.handoff = Handoff(store, self.services)
        self.playnow_completion_lock = threading.Lock()
        self.playnow_completions = {}
        self.telemetry = deque(maxlen=500)
        self.telemetry_lock = threading.Lock()
        self.recs_lock = threading.Lock()
        self.recs_cache: tuple[tuple, float, dict] | None = None
        super().__init__(address, Handler)

    def track_playnow_completion(self, data, user_id, key, pos, duration):
        media_id = watchlist_media_id(data.get("tmdbId"))
        kind = data.get("mediaType") or "movie"
        if not media_id or kind not in ("movie", "tv") or duration <= 60:
            return
        session = data.get("sessionId")
        explicit_session = isinstance(session, str) and 0 < len(session) <= 128
        identity = user_id, key, kind, media_id, session if explicit_session else None
        with self.playnow_completion_lock:
            if pos / duration < 0.85:
                if not explicit_session and pos / duration < 0.25:
                    self.playnow_completions.pop(identity, None)
                return
            now = time.monotonic()
            previous = self.playnow_completions.get(identity)
            if previous is not None and (explicit_session or now - previous < 6 * 3600):
                return
            self.store.record({"ts": timestamp(), "source": "watched_complete", "userId": user_id,
                               "tmdbId": media_id, "mediaType": kind, "title": data.get("title") or "",
                               "watchedPercent": round(pos / duration * 100, 1), "completed": True})
            self.playnow_completions.pop(identity, None)
            self.playnow_completions[identity] = now
            if len(self.playnow_completions) > 2048:
                self.playnow_completions.pop(next(iter(self.playnow_completions)))
        threading.Thread(target=self.services.remove_from_watchlist, args=(media_id, kind), daemon=True).start()

    def get_recommendations(self, library: list[str]) -> dict:
        key = (self.store.version, tuple(sorted(set(str(x) for x in library))))
        now = time.monotonic()
        with self.recs_lock:
            if self.recs_cache and self.recs_cache[0] == key and now - self.recs_cache[1] < 300:
                return self.recs_cache[2]
        result = recommend(self.store, self.fetcher, library)
        with self.recs_lock:
            if self.store.version == key[0]:
                self.recs_cache = (key, time.monotonic(), result)
        return result


class Handler(BaseHTTPRequestHandler):
    server: CineraServer

    def log_message(self, fmt, *args):
        # HLS clients authenticate with a query string. Keep URLs out of logs.
        pass

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")

    def _send(self, data, status=200, content_type="application/json", cache_control=None):
        if content_type == "application/json":
            data = json.dumps(data, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        if cache_control:
            self.send_header("Cache-Control", cache_control)
        self._cors()
        self.end_headers()
        self.wfile.write(data)

    def _token(self, query):
        for name in ("api_key", "ApiKey"):
            if name in query:
                return query[name][0]
        auth = self.headers.get("Authorization", "")
        match = re.search(r'Token=(?:"([^"]+)"|([^,\s]+))', auth)
        if match:
            return match[1] or match[2]
        return auth[7:].strip() if auth.lower().startswith("bearer ") else ""

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.end_headers()

    def do_GET(self):
        self._dispatch(False)

    def do_POST(self):
        self._dispatch(True)

    def _dispatch(self, post: bool):
        try:
            url = urlsplit(self.path)
            if not post and url.path == "/health":
                return self._send({"ok": True})
            query = parse_qs(url.query)
            token = self._token(query)
            user = self.server.token_validator(token)
            if user is not True and not isinstance(user, dict):
                return self._send({"error": "unauthorized"}, 401)
            if post and url.path == "/api/library/delete" and user is not True:
                if ({"isAdmin", "canDelete"} & user.keys()
                        and not (user.get("isAdmin") or user.get("canDelete"))):
                    return self._send({"error": "forbidden"}, 403)
            user_id = (user.get("id") or user.get("Id")) if isinstance(user, dict) else None
            if not user_id:
                # Boolean overrides can authenticate fixture tokens without a Jellyfin account.
                user_id = hashlib.sha256(token.encode()).hexdigest()
            if post:
                return self._post(url.path, token, user_id)
            return self._get(url.path, token, query, user_id)
        except APIError as exc:
            return self._send({"ok": False, "error": str(exc)}, exc.status)
        except (ValueError, TypeError, OverflowError, csv.Error) as exc:
            logging.info("Invalid Cinera request (%s)", type(exc).__name__)
            return self._send({"ok": False, "error": "invalid_request"}, 400)
        except (BrokenPipeError, ConnectionResetError):
            return
        except (OSError, sqlite3.Error) as exc:
            logging.warning("Cinera request failed (%s)", type(exc).__name__)
            return self._send({"ok": False, "error": "service_unavailable"}, 502)

    def _body(self, provider=None):
        length = int(self.headers.get("Content-Length") or 0)
        if length < 0 or length > MAX_BODY_BYTES:
            raise APIError("Request body exceeds the supported size", 413)
        raw = self.rfile.read(length).decode("utf-8-sig") if length else "{}"
        if provider in ("netflix", "letterboxd") and self.headers.get_content_type() != "application/json":
            return raw
        data = json.loads(raw, parse_constant=self._invalid_number, parse_float=self._finite_float)
        if provider:
            if isinstance(data, dict) and "content" in data:
                return data["content"]
            return data
        if not isinstance(data, dict):
            raise ValueError("Expected JSON object")
        return data

    @staticmethod
    def _invalid_number(value):
        raise ValueError("Nonfinite JSON value")

    @staticmethod
    def _finite_float(value):
        number = float(value)
        if not math.isfinite(number):
            raise ValueError("Nonfinite JSON value")
        return number

    def _get(self, path, token, query, user_id):
        store, services = self.server.store, self.server.services
        if path == "/api/server/info":
            return self._send({"name": "Cinera Server", "version": VERSION,
                               "releasePresets": list(PRESETS), "importProviders": list(SOURCES)})
        if path == "/api/recommendations":
            library = services.library_ids(token) + query.get("inLibrary", [])
            return self._send(self.server.get_recommendations(library))
        if path == "/api/import/runs":
            return self._send({"runs": store.import_runs()})
        if path == "/api/preferences/device":
            device_id = query.get("deviceId", [""])[0]
            if not device_id:
                raise ValueError("deviceId is required")
            return self._send(store.preference(device_id))
        if path == "/api/subtitles/status":
            return self._send(services.subtitles())
        if path == "/api/history":
            played = services.played_library_ids(token)
            history = store.history()
            history["watchedTmdbIds"] = sorted(set(history["watchedTmdbIds"]) | {
                int(media_id) for kind, media_id in played - history["explicitlyUnwatched"]
            })
            return self._send({key: history[key] for key in ("entries", "watchedTmdbIds", "ratings", "ratingsByTmdbId")})
        if path == "/api/handoff/current":
            return self._send(self.server.handoff.current(user_id))
        if path == "/api/telemetry":
            with self.server.telemetry_lock:
                events = list(self.server.telemetry)[-50:]
            return self._send({"events": events})
        if path == "/api/status":
            with playnow.state_lock:
                items = list(playnow.torrent_statuses.values())
                queue_items = playnow.queue_torrents()
            names, ids = services.completed()
            return self._send({"items": items, "completedNames": names, "completedTmdbIds": ids,
                               "playNowProgress": store.progress(),
                               "tvQueues": grouped_tv_queues(store, queue_items)})
        if path.startswith("/stream/"):
            return self._stream(path, token)
        return self._send({"error": "not_found"}, 404)

    def _post(self, path, token, user_id):
        store, services = self.server.store, self.server.services
        if path.startswith("/api/import/"):
            provider = path.removeprefix("/api/import/")
            if provider not in SOURCES:
                return self._send({"error": "not_found"}, 404)
            completed = set()
            resolver = partial(self.server.tmdb.resolve_for_import, source=provider)
            run = import_history(store, provider, self._body(provider), resolver, completed=completed)
            if completed:
                threading.Thread(target=services.remove_imported_from_watchlist,
                                 args=(completed,), daemon=True).start()
            return self._send({"ok": True, **run})
        data = self._body()
        if path == "/api/history/backfill-tmdb":
            resolver = self.server.tmdb.resolve_for_import
            result = store.backfill_unlinked(resolver, limit=data.get("limit", 500),
                                             netflix_resolver=partial(resolver, source="netflix"))
            return self._send({"ok": True, **result})
        if path == "/api/releases/score":
            releases = data.get("releases")
            if releases is None:
                return self._send(score_release(data.get("release", data),
                                                data.get("preset", "4k_compact"),
                                                data.get("preferHdr", True)))
            if not isinstance(releases, list) or not all(isinstance(release, dict) for release in releases):
                raise ValueError("Expected a list of release objects")
            rated = [score_release(release, data.get("preset", "4k_compact"),
                                   data.get("preferHdr", True)) for release in releases]
            return self._send({"releases": sorted(rated, key=lambda x: (x["blocked"], -x["score"]))})
        if path == "/api/download/smart":
            return self._send(services.smart_download(data))
        if path == "/api/preferences/device":
            return self._send(store.save_preference(str(data.get("deviceId") or "").strip(),
                                                    data.get("hdr")))
        if path == "/api/playback/plan":
            preference = store.preference(str(data.get("deviceId") or ""))
            return self._send(plan_playback(data.get("media") or {}, data.get("device") or {},
                                            preference["hdr"], data.get("subtitles")))
        if path == "/api/telemetry":
            data["ts"] = time.time()
            with self.server.telemetry_lock:
                self.server.telemetry.append(data)
            return self._send({"ok": True})
        if path.startswith("/api/handoff/"):
            return self._send(*self.server.handoff.post(path, data, token, user_id))
        if path == "/api/history/rating":
            if "tier" not in data or not isinstance(data.get("markWatched", False), bool):
                raise ValueError("A tier and optional boolean markWatched are required")
            mark_watched = data.get("markWatched", False)
            item_id = str(data.get("itemId") or "").strip()
            rating = store.rate(data.get("mediaType"), str(data.get("tmdbId") or "").strip(),
                                str(data.get("title") or "").strip(), data["tier"],
                                mark_watched=mark_watched, item_id=item_id or None)
            if mark_watched:
                services.sync_watched(token, rating["mediaType"], rating["tmdbId"], item_id, True)
                services.remove_from_watchlist(rating["tmdbId"], rating["mediaType"])
            return self._send({"ok": True, **rating})
        if path == "/api/history/watched":
            media_id = str(data.get("tmdbId") or "").strip()
            kind = str(data.get("mediaType") or "movie").strip()
            title = str(data.get("title") or "").strip()
            item_id = str(data.get("itemId") or "").strip()
            watched = bool(data.get("watched", True))
            store.record({"ts": timestamp(), "source": "manual_watched", "tmdbId": media_id,
                          "mediaType": kind, "title": title, "itemId": item_id or None,
                          "watched": watched, "completed": watched, "played": watched})
            services.sync_watched(token, kind, media_id, item_id, watched)
            if watched and watchlist_media_id(media_id):
                services.remove_from_watchlist(media_id, kind)
            return self._send({"ok": True, "tmdbId": media_id, "watched": watched})
        if path == "/api/continue-watching/remove":
            item_id = data.get("itemId")
            media_id = data.get("tmdbId")
            title = data.get("title")
            torrent_hash = data.get("hash")
            if (not isinstance(item_id, str) or not re.fullmatch(r"[A-Za-z0-9_-]+", item_id)
                    or (media_id is not None and (type(media_id) is not int or media_id <= 0))
                    or any(value is not None and not isinstance(value, str)
                           for value in (title, torrent_hash))):
                raise ValueError("Invalid resume item")
            if item_id == "playnow":
                if not torrent_hash or not torrent_hash.strip():
                    raise ValueError("Download resume removal requires a hash")
            else:
                services.reset_resume(token, item_id)
            store.delete_progress(torrent_hash=torrent_hash or "", tmdb_id=media_id, title=title or "")
            return self._send({"ok": True})
        if path == "/api/playnow/progress":
            torrent_hash = str(data.get("hash") or "").strip()
            title = str(data.get("title") or "").strip()
            key = torrent_hash or title.lower()
            pos, duration = (float(data.get(field) or 0)
                             for field in ("positionSeconds", "durationSeconds"))
            if not math.isfinite(pos) or not math.isfinite(duration):
                raise ValueError("Invalid progress")
            if key and pos > 0:
                store.save_progress(key, {"hash": torrent_hash, "tmdbId": data.get("tmdbId"),
                                          "title": title, "positionSeconds": round(pos, 2),
                                          "durationSeconds": round(duration, 2) if duration > 0 else None,
                                          "updatedAt": time.time()})
            self.server.track_playnow_completion(data, user_id, key, pos, duration)
            return self._send({"ok": True})
        if path in ("/api/tv/download-show", "/api/tv/download-episodes"):
            try:
                legacy = path == "/api/tv/download-episodes"
                return self._send(services.download_episodes(store, data, legacy=legacy))
            except APIError as exc:
                if exc.status == 503:
                    raise APIError("Sonarr API key not configured", 500) from exc
                raise
            except OSError as exc:
                raise APIError("Sonarr episode download failed", 500) from exc
        if path == "/api/tv/queue/cancel":
            return self._send(services.cancel_tv_queue(store, data))
        if path == "/api/library/delete":
            return self._send(services.delete(store, token, data))
        return self._send({"error": "not_found"}, 404)

    def _stream(self, path, token):
        parts = path.split("/")
        if len(parts) != 4 or not re.fullmatch(r"[\w-]+\.(?:m3u8|ts)", parts[3]):
            return self._send({"error": "not_found"}, 404)
        torrent_hash, filename = parts[2:]
        with playnow.state_lock:
            info = playnow.stream_status(torrent_hash)
            session = playnow.hls_sessions.get(torrent_hash) or {}
            file_path = info.get("filePath") or session.get("file_path")
        if not file_path:
            return self._send({"error": "not_found"}, 404)
        out_dir = playnow.ensure_hls_session(torrent_hash, file_path)
        target = (out_dir / filename).resolve()
        if not target.is_relative_to(out_dir.resolve()) or not target.is_file():
            return self._send({"error": "not_found"}, 404)
        data = target.read_bytes()
        content_type = "video/mp2t"
        if filename.endswith(".m3u8"):
            query = urlencode({"api_key": token})
            lines = data.decode("utf-8", errors="replace").splitlines()
            data = ("\n".join(f"{line}?{query}" if line.endswith(".ts") and not line.startswith("#")
                              else line for line in lines) + "\n").encode()
            content_type = "application/vnd.apple.mpegurl"
        return self._send(data, content_type=content_type, cache_control="no-cache")


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    path = Path(os.environ.get("CINERA_DB_PATH", "/data/playnow/cinera.db"))
    history = os.environ.get("WATCH_HISTORY_PATH")
    progress = os.environ.get("PLAYNOW_PROGRESS_PATH")
    store = Store(path, Path(history) if history else None, Path(progress) if progress else None)
    address = os.environ.get("CINERA_HOST", "0.0.0.0"), int(os.environ.get("CINERA_PORT", "8097"))
    stop = threading.Event()
    with CineraServer(address, store) as server:
        advance = partial(advance_tv_queues, store, server.services)
        threading.Thread(target=playnow.poller_loop, args=(stop, advance), daemon=True).start()
        logging.info("Cinera Server listening on port %s", server.server_port)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            stop.set()
