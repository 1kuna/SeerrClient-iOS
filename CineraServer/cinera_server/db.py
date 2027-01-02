"""Permanent watch events and derived state in SQLite."""

from __future__ import annotations

import json
import logging
import sqlite3
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing, contextmanager
from datetime import datetime, timezone
from pathlib import Path


RATING_TIERS = ("dislike", "like", "love")


def is_watched(event: dict) -> bool:
    return bool(event.get("completed") or event.get("played")
                or float(event.get("watchedPercent") or 0) >= 85)


def timestamp() -> str:
    return datetime.now(timezone.utc).isoformat()


def media_identity(event: dict) -> tuple[str, str]:
    kind = str(event.get("mediaType") or ("tv" if event.get("episodeTitle") else "movie")).lower()
    kind = "tv" if kind in ("tv", "series", "show") else "movie"
    media_id = str(event.get("tmdbId") or "").strip()
    if media_id.isdigit() and int(media_id) > 0:
        return kind, str(int(media_id))
    title = " ".join(str(event.get("title") or "").casefold().split())
    return kind, f"title:{title}:{event.get('year') or ''}" if title else ""


class Store:
    def __init__(self, path: Path, history_path: Path | None = None,
                 progress_path: Path | None = None):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._mem_cache: dict[str, tuple[float, object]] = {}
        self._mem_lock = threading.Lock()
        self._version_lock = threading.Lock()
        self.version = 0
        with closing(sqlite3.connect(self.path)) as conn:
            conn.execute("PRAGMA journal_mode=WAL")
            conn.executescript("""
                CREATE TABLE IF NOT EXISTS watch_events (
                    id INTEGER PRIMARY KEY, dedupe_key TEXT UNIQUE, payload TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS watched_state (
                    kind TEXT NOT NULL, media_id TEXT NOT NULL, watched INTEGER NOT NULL,
                    PRIMARY KEY(kind, media_id)
                );
                CREATE TABLE IF NOT EXISTS ratings (
                    kind TEXT NOT NULL, media_id TEXT NOT NULL,
                    tier TEXT NOT NULL CHECK(tier IN ('dislike', 'like', 'love')),
                    updated_at TEXT NOT NULL, PRIMARY KEY(kind, media_id)
                );
                CREATE TABLE IF NOT EXISTS import_runs (
                    id INTEGER PRIMARY KEY, source TEXT NOT NULL, created_at TEXT NOT NULL,
                    imported INTEGER NOT NULL, skipped INTEGER NOT NULL
                );
                CREATE TABLE IF NOT EXISTS device_preferences (
                    device_id TEXT PRIMARY KEY, hdr TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS tmdb_cache (
                    key TEXT PRIMARY KEY, payload TEXT NOT NULL, expires_at REAL NOT NULL
                );
                CREATE TABLE IF NOT EXISTS playnow_progress (
                    key TEXT PRIMARY KEY, updated_at REAL NOT NULL, payload TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS tv_download_queue (
                    series_id INTEGER NOT NULL,
                    tmdb_id INTEGER NOT NULL,
                    title TEXT NOT NULL,
                    poster_path TEXT,
                    season_number INTEGER NOT NULL,
                    episode_number INTEGER NOT NULL,
                    episode_title TEXT,
                    sonarr_episode_id INTEGER NOT NULL,
                    status TEXT NOT NULL CHECK(status IN
                        ('queued', 'searching', 'downloading', 'completed', 'failed')),
                    search_started_at REAL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY(series_id, season_number, episode_number)
                );
                CREATE TABLE IF NOT EXISTS migrations (name TEXT PRIMARY KEY);
            """)
        self._migrate_history(history_path or self.path.with_name("watch_history.jsonl"))
        self._migrate_progress(progress_path or self.path.with_name("playnow_progress.json"))

    def _bump_version(self):
        with self._version_lock:
            self.version += 1

    @contextmanager
    def _connection(self, write: bool = False):
        with closing(sqlite3.connect(self.path, timeout=15)) as conn, conn:
            conn.row_factory = sqlite3.Row
            if write:
                conn.execute("BEGIN IMMEDIATE")
            yield conn

    @staticmethod
    def _set_watched(conn, event: dict, *, backfill: bool = False):
        kind, media_id = media_identity(event)
        if not media_id:
            return
        if event.get("source") == "manual_watched":
            watched = bool(event.get("watched", True))
        elif is_watched(event):
            watched = True
        else:
            return
        # A backfill preserves a watched decision already in the store.
        update = "DO NOTHING" if backfill else "DO UPDATE SET watched=excluded.watched"
        conn.execute(
            "INSERT INTO watched_state VALUES (?, ?, ?) "
            f"ON CONFLICT(kind, media_id) {update}", (kind, media_id, watched)
        )

    def _record(self, conn, event: dict, key: str | None = None,
                *, bump_version: bool = True) -> int | None:
        cursor = conn.execute(
            "INSERT INTO watch_events(dedupe_key, payload) VALUES (?, ?) "
            "ON CONFLICT(dedupe_key) DO NOTHING", (key, json.dumps(event))
        )
        if cursor.rowcount:
            self._set_watched(conn, event, backfill=bool(key and key.startswith("import:")))
            if bump_version:
                self._bump_version()
            return cursor.lastrowid
        return None

    def _enrich(self, conn, row, details: dict, *, backfill: bool, stale=None) -> bool:
        if row is None or not details.get("tmdbId"):
            return False
        event = json.loads(row["payload"])
        old_identity = media_identity(event)
        enriched = {**event, **details}
        identity = media_identity(enriched)
        if not identity[1].isdigit() or (old_identity[1].isdigit() and (backfill or old_identity != identity)):
            return False
        if enriched == event:
            return False
        if backfill and conn.execute(
            "SELECT 1 FROM watched_state WHERE kind=? AND media_id=? AND watched=0",
            old_identity,
        ).fetchone():
            self._set_watched(conn, {**enriched, "source": "manual_watched", "watched": False},
                              backfill=True)
        conn.execute("UPDATE watch_events SET payload=? WHERE id=?",
                     (json.dumps(enriched), row["id"]))
        if stale is None:
            self._bump_version()
        if identity == old_identity:
            return True
        if stale is not None:
            stale.add(old_identity)
        else:
            self._remove_stale_watched(conn, {old_identity})
        if not backfill:
            # A manual update made while enrichment was pending takes precedence.
            for later in conn.execute("SELECT payload FROM watch_events WHERE id > ?", (row["id"],)):
                later_event = json.loads(later["payload"])
                if later_event.get("source") == "manual_watched" and media_identity(later_event) == identity:
                    return True
        self._set_watched(conn, enriched, backfill=backfill)
        return True

    @staticmethod
    def _remove_stale_watched(conn, stale):
        if stale:
            remaining = {media_identity(json.loads(row[0]))
                         for row in conn.execute("SELECT payload FROM watch_events")}
            conn.executemany("DELETE FROM watched_state WHERE kind=? AND media_id=?",
                             stale - remaining)

    def backfill_unlinked(self, resolver, *, limit: int = 500, netflix_resolver=None) -> dict:
        """Resolve each unlinked identity once and update history in place."""
        if type(limit) is not int or limit <= 0:
            raise ValueError("Expected positive integer limit")

        with self._connection() as conn:
            titles = {}
            last_id = 0
            for row in conn.execute("SELECT id, payload FROM watch_events ORDER BY id"):
                last_id = row["id"]
                event = json.loads(row["payload"])
                identity = media_identity(event)
                if not identity[1].startswith("title:"):
                    continue
                if identity not in titles and len(titles) < limit:
                    titles[identity] = event
                elif identity in titles and event.get("source") != "netflix":
                    # A shared title with non-Netflix history needs an exact, same-kind match.
                    titles[identity] = event

        def lookup(pair):
            (kind, _), event = pair
            resolve = netflix_resolver if netflix_resolver and event.get("source") == "netflix" else resolver
            match = resolve(kind, event["title"], event.get("year"))
            if match and match.get("tmdbId"):
                return {"tmdbId": match["tmdbId"], "mediaType": match.get("mediaType") or kind,
                        "title": match.get("title") or event["title"],
                        "year": match.get("year") or event.get("year")}
            return None

        with ThreadPoolExecutor(max_workers=8) as workers:
            resolved = dict(zip(titles, workers.map(lookup, titles.items())))

        enriched, remaining = 0, 0
        stale = set()
        with self._connection(write=True) as conn:
            rows = conn.execute("SELECT id, payload FROM watch_events ORDER BY id").fetchall()
            for row in rows:
                event = json.loads(row["payload"])
                identity = media_identity(event)
                if identity[1].isdigit():
                    continue
                details = resolved.get(identity) if row["id"] <= last_id else None
                if details and self._enrich(conn, row, details, backfill=True, stale=stale):
                    enriched += 1
                else:
                    remaining += 1
            self._remove_stale_watched(conn, stale)
        if enriched:
            self._bump_version()
        return {"checked": len(titles), "enrichedEvents": enriched,
                "matchedTitles": len(stale), "remaining": remaining}

    def _migrate_history(self, path: Path):
        with self._connection(write=True) as conn:
            if not path.exists() or conn.execute(
                "SELECT 1 FROM migrations WHERE name='legacy-history'"
            ).fetchone():
                return
            with path.open(encoding="utf-8") as source:
                for number, line in enumerate(source, 1):
                    try:
                        event = json.loads(line)
                        if not isinstance(event, dict):
                            raise ValueError("history row must be an object")
                        float(event.get("watchedPercent") or 0)
                    except (ValueError, TypeError):
                        logging.warning("Skipping invalid legacy history row %d", number)
                        continue
                    self._record(conn, event)
            conn.execute("INSERT INTO migrations VALUES ('legacy-history')")

    def _migrate_progress(self, path: Path):
        with self._connection(write=True) as conn:
            if not path.exists() or conn.execute(
                "SELECT 1 FROM migrations WHERE name='legacy-progress'"
            ).fetchone():
                return
            try:
                entries = json.loads(path.read_text(encoding="utf-8"))
                if not isinstance(entries, dict):
                    raise ValueError("legacy progress must be an object")
                rows = [(key, float(value.get("updatedAt") or 0), json.dumps(value))
                        for key, value in entries.items() if isinstance(value, dict)]
            except (ValueError, TypeError):
                logging.warning("Could not migrate legacy progress. The source file was retained.")
                return
            conn.executemany("INSERT OR IGNORE INTO playnow_progress VALUES (?, ?, ?)", rows)
            conn.execute("INSERT INTO migrations VALUES ('legacy-progress')")

    def record(self, event: dict, key: str | None = None) -> bool:
        return self.record_event(event, key) is not None

    def record_event(self, event: dict, key: str | None = None) -> int | None:
        with self._connection(write=True) as conn:
            return self._record(conn, event, key)

    def enrich_event(self, event_id: int, details: dict):
        with self._connection(write=True) as conn:
            row = conn.execute("SELECT id, payload FROM watch_events WHERE id=?", (event_id,)).fetchone()
            self._enrich(conn, row, details, backfill=False)

    def rate(self, kind: str, media_id: str, title: str, tier: str | None,
             *, mark_watched: bool = False, item_id: str | None = None) -> dict:
        if tier == "none":
            tier = None
        if (kind not in ("movie", "tv") or not media_id.isascii() or not media_id.isdigit()
                or int(media_id) <= 0 or tier not in (*RATING_TIERS, None)):
            raise ValueError("Invalid rating")
        media_id = str(int(media_id))
        with self._connection(write=True) as conn:
            now = timestamp()
            event = {"ts": now, "tmdbId": media_id, "mediaType": kind, "title": title}
            if tier is None:
                conn.execute("DELETE FROM ratings WHERE kind=? AND media_id=?", (kind, media_id))
            else:
                conn.execute(
                    "INSERT INTO ratings VALUES (?, ?, ?, ?) ON CONFLICT(kind, media_id) "
                    "DO UPDATE SET tier=excluded.tier, updated_at=excluded.updated_at",
                    (kind, media_id, tier, now),
                )
            self._record(conn, {**event, "source": "manual_rating", "tier": tier})
            if mark_watched:
                self._record(conn, {**event, "source": "manual_watched", "itemId": item_id,
                                    "watched": True, "completed": True, "played": True})
        self._bump_version()
        return {"tmdbId": media_id, "mediaType": kind, "tier": tier}

    def history(self) -> dict:
        with self._connection() as conn:
            conn.execute("BEGIN")
            entries = [json.loads(row[0]) for row in conn.execute(
                "SELECT payload FROM watch_events ORDER BY id"
            )]
            watched = {(row[0], row[1]) for row in conn.execute(
                "SELECT kind, media_id FROM watched_state WHERE watched=1"
            )}
            explicitly_unwatched = {(row[0], row[1]) for row in conn.execute(
                "SELECT kind, media_id FROM watched_state WHERE watched=0"
            )}
            rating_rows = conn.execute(
                "SELECT kind, media_id, tier FROM ratings ORDER BY updated_at, rowid"
            ).fetchall()
        # The flat map uses the most recently updated tier when types share an ID.
        ratings = {f"{kind}-{media_id}": tier for kind, media_id, tier in rating_rows}
        ratings_by_id = {media_id: tier for _, media_id, tier in rating_rows}
        # Replay the original cross-type ordering for the legacy flat ID list.
        legacy = {}
        for event in entries:
            _, media_id = media_identity(event)
            if not media_id.isdigit():
                continue
            if event.get("source") == "manual_watched":
                legacy[int(media_id)] = bool(event.get("watched", True))
            elif is_watched(event):
                if event.get("source") in ("netflix", "letterboxd", "simkl", "trakt"):
                    legacy.setdefault(int(media_id), True)
                else:
                    legacy[int(media_id)] = True
        unwatched_ids = {media_id for _, media_id in explicitly_unwatched}
        watched_ids = {media_id for _, media_id in watched}
        return {"entries": entries, "watchedTmdbIds": sorted(
            media_id for media_id, done in legacy.items() if done
            and (str(media_id) not in unwatched_ids or str(media_id) in watched_ids)
        ), "watched": watched, "explicitlyUnwatched": explicitly_unwatched,
            "ratings": ratings, "ratingsByTmdbId": ratings_by_id}

    def import_events(self, source: str, events: list[tuple[str, dict]], *, completed=None) -> dict:
        stale = set()
        with self._connection(write=True) as conn:
            imported = matched = 0
            for key, event in events:
                dedupe_key = f"import:{key}"
                if self._record(conn, event, dedupe_key, bump_version=False):
                    imported += 1
                    changed = True
                elif media_identity(event)[1].isdigit():
                    row = conn.execute("SELECT id, payload FROM watch_events WHERE dedupe_key=?",
                                       (dedupe_key,)).fetchone()
                    details = {key: event[key] for key in ("tmdbId", "year", "mediaType", "title")
                               if key in event and event[key] is not None}
                    changed = self._enrich(conn, row, details, backfill=True, stale=stale)
                    imported += changed
                else:
                    changed = False
                if changed:
                    kind, media_id = media_identity(event)
                    if media_id.isdigit():
                        matched += 1
                        if completed is not None and event.get("completed"):
                            completed.add((media_id, kind))
            self._remove_stale_watched(conn, stale)
            run = {"source": source, "createdAt": timestamp(), "imported": imported,
                   "skipped": len(events) - imported}
            run["id"] = conn.execute(
                "INSERT INTO import_runs(source, created_at, imported, skipped) VALUES (?, ?, ?, ?)",
                tuple(run.values()),
            ).lastrowid
        if imported:
            self._bump_version()
        return {**run, "matched": matched}

    def import_runs(self) -> list[dict]:
        with self._connection() as conn:
            return [dict(row) for row in conn.execute(
                "SELECT id, source, created_at AS createdAt, imported, skipped "
                "FROM import_runs ORDER BY id DESC"
            )]

    def save_progress(self, key: str, entry: dict):
        with self._connection(write=True) as conn:
            conn.execute(
                "INSERT INTO playnow_progress VALUES (?, ?, ?) ON CONFLICT(key) "
                "DO UPDATE SET updated_at=excluded.updated_at, payload=excluded.payload "
                "WHERE excluded.updated_at >= playnow_progress.updated_at",
                (key, entry["updatedAt"], json.dumps(entry)),
            )
            conn.execute("DELETE FROM playnow_progress WHERE updated_at < ?",
                         (time.time() - 14 * 86400,))

    def delete_progress(self, *, torrent_hash: str = "", tmdb_id: int | None = None,
                        title: str = ""):
        hash_key = torrent_hash.strip().casefold()
        id_key = str(tmdb_id) if tmdb_id is not None else ""
        title_key = " ".join(title.casefold().split())
        if not (hash_key or id_key or title_key):
            return
        with self._connection(write=True) as conn:
            matches = []
            for key, payload in conn.execute("SELECT key, payload FROM playnow_progress"):
                entry = json.loads(payload)
                saved_hash = str(entry.get("hash") or "").strip().casefold()
                saved_title = " ".join(str(entry.get("title") or "").casefold().split())
                if ((hash_key and hash_key in (key.casefold(), saved_hash))
                        or (id_key and id_key == str(entry.get("tmdbId")))
                        or (title_key and title_key == (saved_title or " ".join(key.casefold().split())))):
                    matches.append((key,))
            conn.executemany("DELETE FROM playnow_progress WHERE key=?", matches)

    def progress(self) -> dict:
        with self._connection() as conn:
            return {row[0]: json.loads(row[1]) for row in conn.execute(
                "SELECT key, payload FROM playnow_progress"
            )}

    def enqueue_tv_episodes(self, series_id, tmdb_id, title, poster_path, episodes: list[dict]) -> list[dict]:
        episodes = sorted(episodes, key=lambda ep: (int(ep["seasonNumber"]), int(ep["episodeNumber"])))
        now = time.time()
        with self._connection(write=True) as conn:
            conn.executemany("""
                INSERT INTO tv_download_queue VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued', NULL, ?)
                ON CONFLICT(series_id, season_number, episode_number) DO UPDATE SET
                    tmdb_id = excluded.tmdb_id, title = excluded.title,
                    poster_path = COALESCE(excluded.poster_path, tv_download_queue.poster_path),
                    episode_title = excluded.episode_title, sonarr_episode_id = excluded.sonarr_episode_id,
                    status = 'queued', search_started_at = NULL, updated_at = excluded.updated_at
                WHERE tv_download_queue.status IN ('queued', 'failed')
            """, [(series_id, tmdb_id, title, poster_path, ep["seasonNumber"], ep["episodeNumber"],
                   ep.get("title"), ep["id"], now) for ep in episodes])
            return [dict(conn.execute("""
                SELECT * FROM tv_download_queue
                WHERE series_id = ? AND season_number = ? AND episode_number = ?
            """, (series_id, ep["seasonNumber"], ep["episodeNumber"])).fetchone()) for ep in episodes]

    def tv_queue_rows(self, tmdb_id=None, *, series_id=None) -> list[dict]:
        with self._connection() as conn:
            rows = conn.execute("""
                SELECT * FROM tv_download_queue
                WHERE (? IS NULL OR tmdb_id = ?) AND (? IS NULL OR series_id = ?)
                ORDER BY series_id, season_number, episode_number
            """, (tmdb_id, tmdb_id, series_id, series_id))
            return [dict(row) for row in rows]

    def update_tv_episode_status(self, series_id, season_number, episode_number, status, search_started_at=None):
        with self._connection(write=True) as conn:
            conn.execute("""
                UPDATE tv_download_queue SET status = ?, search_started_at = ?, updated_at = ?
                WHERE series_id = ? AND season_number = ? AND episode_number = ?
            """, (status, search_started_at, time.time(), series_id, season_number, episode_number))

    def clear_tv_queue(self, tmdb_id=None, series_id=None):
        with self._connection(write=True) as conn:
            if tmdb_id is not None or series_id is not None:
                conn.execute("""
                    DELETE FROM tv_download_queue
                    WHERE (? IS NULL OR tmdb_id = ?) AND (? IS NULL OR series_id = ?)
                """, (tmdb_id, tmdb_id, series_id, series_id))
            else:
                conn.execute("""
                    DELETE FROM tv_download_queue WHERE series_id IN (
                        SELECT series_id FROM tv_download_queue GROUP BY series_id
                        HAVING MAX(status != 'completed') = 0 AND MAX(updated_at) < ?
                    )
                """, (time.time() - 120,))

    def preference(self, device_id: str) -> dict:
        with self._connection() as conn:
            row = conn.execute(
                "SELECT hdr FROM device_preferences WHERE device_id=?", (device_id,)
            ).fetchone()
        return {"deviceId": device_id, "hdr": row[0] if row else "auto"}

    def save_preference(self, device_id: str, hdr: str) -> dict:
        if not device_id or hdr not in ("auto", "on", "off"):
            raise ValueError("A deviceId and hdr of auto, on, or off are required")
        with self._connection(write=True) as conn:
            conn.execute("INSERT INTO device_preferences VALUES (?, ?) ON CONFLICT(device_id) "
                         "DO UPDATE SET hdr=excluded.hdr", (device_id, hdr))
        return {"deviceId": device_id, "hdr": hdr}

    def cache_get(self, key: str):
        now = time.time()
        with self._mem_lock:
            hit = self._mem_cache.get(key)
            if hit is not None:
                if hit[0] > now:
                    return hit[1]
                self._mem_cache.pop(key, None)
        with self._connection() as conn:
            row = conn.execute("SELECT payload, expires_at FROM tmdb_cache WHERE key=? AND expires_at>?",
                               (key, now)).fetchone()
        if not row:
            return None
        value = json.loads(row[0])
        with self._mem_lock:
            if len(self._mem_cache) > 2048:
                self._mem_cache.clear()
            self._mem_cache[key] = (float(row[1]), value)
        return value

    def cache_put(self, key: str, payload, ttl: int = 7 * 86400):
        expires = time.time() + ttl
        with self._mem_lock:
            if len(self._mem_cache) > 2048:
                self._mem_cache.clear()
            self._mem_cache[key] = (expires, payload)
        try:
            with closing(sqlite3.connect(self.path, timeout=2)) as conn, conn:
                conn.execute("INSERT OR REPLACE INTO tmdb_cache VALUES (?, ?, ?)",
                             (key, json.dumps(payload), expires))
        except sqlite3.OperationalError:
            # Never stall user writes on a cache persistence contention.
            pass
