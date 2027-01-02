"""Normalize exports into idempotent watch events."""

from __future__ import annotations

import csv
import io
import json
import re
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

from .db import Store, media_identity

SOURCES = ("netflix", "letterboxd", "trakt", "simkl")


def _date(value) -> str | None:
    value = str(value or "").strip()
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        for pattern in ("%m/%d/%y", "%m/%d/%Y"):
            try:
                parsed = datetime.strptime(value, pattern)
                break
            except ValueError:
                continue
        else:
            return None
    return (parsed.replace(tzinfo=timezone.utc) if parsed.tzinfo is None else
            parsed.astimezone(timezone.utc)).isoformat()


def _int(value) -> int | None:
    raw = str(value or "").strip()
    return int(raw) if raw.isdigit() and int(raw) > 0 else None


def _rating(value, scale: int) -> float | None:
    try:
        number = float(value)
    except (TypeError, ValueError):
        return None
    return round(number * 10 / scale, 2) if 0 < number <= scale else None


def _csv(raw: str, required: set[str]):
    reader = csv.DictReader(io.StringIO(raw.lstrip("\ufeff")))
    if not required.issubset(reader.fieldnames or []):
        raise ValueError(f"CSV must have these columns: {', '.join(sorted(required))}")
    return reader


def _netflix(raw: str):
    tv_marker = re.compile(
        r":\s*(?:(?:season|series|part|volume|chapter|episode)\s+\d|limited series\b)",
        re.I,
    )
    for row in _csv(raw, {"Title", "Date"}):
        raw_title = row["Title"] or ""
        match = tv_marker.search(raw_title)
        title = raw_title[:match.start()] if match else raw_title
        event = {"title": title, "mediaType": "tv" if match else "movie",
                 "ts": _date(row["Date"]), "completed": True}
        if match and re.fullmatch(r":\s*(?:part|volume|chapter|episode)\s+\d+\s*",
                                  raw_title[match.start():], re.I):
            # A final numbered part can be the complete movie title. Keep the legacy dedupe key.
            event["_lookupTitle"] = raw_title.strip()
        yield event


def _letterboxd(raw: str):
    for row in _csv(raw, {"Name", "Year"}):
        rating = _rating(row.get("Rating"), 5)
        watched = row.get("Watched Date") or row.get("Date")
        yield {"title": row["Name"], "mediaType": "movie", "year": _int(row["Year"]),
               "ts": _date(watched), "rating": rating, "completed": True}


def _external(data, source):
    if isinstance(data, str):
        data = json.loads(data.lstrip("\ufeff"))
    if isinstance(data, list):
        items = [(None, None, item) for item in data]
    elif isinstance(data, dict):
        if "data" in data and isinstance(data["data"], (dict, list)):
            yield from _external(data["data"], source)
            return
        groups = {"movies": "movie", "shows": "tv", "tv": "tv", "anime": "tv",
                  "history": None, "ratings": None, "watched": None}
        items = [(key, groups[key], item) for key, rows in data.items()
                 if key in groups and isinstance(rows, list) for item in rows]
        if not items and not any(key in data for key in groups):
            raise ValueError("Unrecognized JSON export")
    else:
        raise ValueError("Expected a JSON object or list")
    for group_name, default, row in items:
        if not isinstance(row, dict):
            continue
        kind = row.get("type") or default
        if kind in ("tv", "show", "episode", "season") or "show" in row:
            media, kind = row.get("show") or row, "tv"
        else:
            media, kind = row.get("movie") or row, "movie"
        if not isinstance(media, dict):
            continue
        ids = media.get("ids") or {}
        watched_at = row.get("last_watched_at") or row.get("watched_at")
        when = _date(watched_at or row.get("rated_at"))
        raw_rating = row.get("rating") if row.get("rating") is not None else row.get("user_rating")
        rating = _rating(raw_rating, 10)
        status = row.get("status")
        completed = bool(when or row.get("plays") or status in (None, "completed", "watching"))
        if source == "trakt" and (group_name == "ratings" or row.get("rated_at") or raw_rating is not None):
            completed = bool(watched_at or _int(row.get("plays")))
        if status in ("plantowatch", "plan_to_watch", "hold", "dropped") and not when:
            continue
        yield {"title": media.get("title") or media.get("name"), "mediaType": kind,
               "tmdbId": _int(ids.get("tmdb")) if isinstance(ids, dict) else None,
               "year": _int(media.get("year")), "ts": when, "rating": rating,
               "completed": completed}


def import_history(store: Store, source: str, data, resolver=None, *, completed=None) -> dict:
    """Import CSV text or parsed JSON, optionally resolving unlinked titles."""
    if source not in SOURCES:
        raise ValueError("Unknown import provider")
    if source in ("netflix", "letterboxd"):
        if not isinstance(data, str):
            raise ValueError("Expected CSV text")
        events = (_netflix if source == "netflix" else _letterboxd)(data)
    else:
        events = _external(data, source)
    normalized, lookups = [], {}
    pending = []
    for event in events:
        event["title"] = str(event["title"] or "").strip()
        event["source"] = source
        if not event["title"] and not event.get("tmdbId"):
            continue
        kind, identity = media_identity(event)
        # Keep the source identity even when canonical metadata changes on a later import.
        key = json.dumps([source, kind, identity, event.get("ts"), event.get("rating"),
                          event["completed"]], ensure_ascii=False)
        normalized.append((key, event))
        lookup_title = event.pop("_lookupTitle", event["title"])
        if resolver and not identity.isdigit():
            lookup_key = media_identity({**event, "title": lookup_title})
            lookups.setdefault(lookup_key, (kind, lookup_title, event.get("year")))
            pending.append((lookup_key, event))
    if lookups:
        with ThreadPoolExecutor(max_workers=8) as workers:
            matches = dict(zip(lookups, workers.map(lambda args: resolver(*args), lookups.values())))
        for lookup_key, event in pending:
            match = matches[lookup_key]
            if match and match.get("tmdbId"):
                event.update(tmdbId=match["tmdbId"], year=event.get("year") or match.get("year"))
                if source == "netflix":
                    event.update(mediaType=match.get("mediaType") or event["mediaType"],
                                 title=match.get("title") or event["title"])
    return store.import_events(source, normalized, completed=completed)
