"""PlayNow handoff session and completion events."""

from __future__ import annotations

import logging
import math
import threading
import time
from urllib.parse import unquote_plus, urlsplit, urlunsplit

from .db import timestamp
from .integrations import watchlist_media_id


def response(payload, status=200):
    return payload, status


def strip_stream_credentials(url: str | None) -> str | None:
    if url is None:
        return None
    if not isinstance(url, str):
        raise ValueError("streamURL must be a string")
    parts = urlsplit(url)
    query = "&".join(
        field for field in parts.query.split("&")
        if unquote_plus(field.partition("=")[0]).casefold() not in {"apikey", "api_key", "token"}
    )
    return urlunsplit(parts._replace(query=query))


class Handoff:
    def __init__(self, store, services):
        self.store = store
        self.services = services
        self.lock = threading.Lock()
        self.sessions = {}
        self.playback = {}

    def _track_playback(self, data, item_id, progress, token, user_id, now):
        session_id = data.get("playSessionId")
        key = user_id, item_id, session_id if isinstance(session_id, str) else None
        stage = int(progress >= 0.25) + int(progress > 0.55) + int(progress >= 0.85)
        with self.lock:
            previous = self.playback.pop(key, None)
            if previous:
                previous_stage, previous_time, finished = previous
                if previous_stage == 3 and (key[2] or stage == 3):
                    self.playback[key] = (previous_stage, now, finished)
                    return finished
                if stage == previous_stage and now - previous_time < 6 * 3600:
                    self.playback[key] = (stage, now, finished)
                    return finished
            finished = threading.Event()
            self.playback[key] = (stage, now, finished)
            if len(self.playback) > 2048:
                self.playback.pop(next(iter(self.playback)))
            if previous is None and stage == 0 and not data.get("seriesName"):
                return None

        media_id = watchlist_media_id(data.get("tmdbId"))
        event = {
            "ts": timestamp(), "source": "watched_complete" if stage == 3 else "watch_progress",
            "itemId": item_id,
            "userId": user_id, "title": data.get("seriesName") or data.get("title") or "",
            "episodeTitle": data.get("title") if data.get("seriesName") else None,
            "mediaType": "tv" if data.get("seriesName") or data.get("mediaType") == "tv" else "movie",
            "tmdbId": media_id,
            "watchedPercent": round(progress * 100, 1) if stage == 3 else min(progress * 100, 84.9),
            "completed": stage == 3,
        }

        def record_playback():
            try:
                event_id = self.store.record_event(event)
            except Exception as exc:
                with self.lock:
                    if self.playback.get(key, (None, None, None))[2] is finished:
                        self.playback.pop(key)
                finished.set()
                logging.warning("Could not record playback event (%s)", type(exc).__name__)
                return
            details = {}
            try:
                details = self.services.completion_details(token, item_id)
                if details.get("tmdbId"):
                    self.store.enrich_event(event_id, details)
            except Exception as exc:
                logging.warning("Could not enrich playback event (%s)", type(exc).__name__)
            try:
                if stage == 3:
                    resolved_id = details.get("tmdbId") or media_id
                    kind = details.get("mediaType") or event["mediaType"]
                    self.services.sync_watched(token, kind, resolved_id, item_id, True)
                    if resolved_id:
                        self.services.remove_from_watchlist(resolved_id, kind)
            finally:
                finished.set()

        worker = threading.Thread(target=record_playback, daemon=True)
        try:
            worker.start()
        except RuntimeError:
            with self.lock:
                self.playback.pop(key, None)
            raise
        return finished

    def current(self, user_id):
        now = time.time()
        with self.lock:
            active = self.sessions.get(user_id, {}).get("active")
            if not active or now - active["updatedAt"] > 60:
                return {"active": None, "serverTime": now}
            out = dict(active)
            if out["isPlaying"]:
                elapsed = max(0.0, min(15.0, now - out["updatedAt"]))
                out["positionSeconds"] = round(out["positionSeconds"] + elapsed, 2)
            return {"active": out, "serverTime": now}

    def post(self, p, data, token, user_id):
        if p == "/api/handoff/heartbeat":
            dev_id = data.get("deviceId", "")
            pos = float(data.get("positionSeconds") or 0)
            duration = float(data.get("durationSeconds") or 0)
            if not math.isfinite(pos) or not math.isfinite(duration):
                raise ValueError("Invalid playback position or duration")
            item_id = str(data.get("itemId") or "")
            now = time.time()
            if data.get("completionOnly") is True:
                if item_id and item_id != "playnow" and duration > 60 and pos / duration >= 0.85:
                    finished = self._track_playback(data, item_id, min(1, pos / duration), token, user_id, now)
                    if finished:
                        finished.wait(timeout=3)
                return response({"ok": True, "shouldPause": False})
            stream_url = strip_stream_credentials(data.get("streamURL"))
            with self.lock:
                state = self.sessions.setdefault(user_id, {
                    "active": None, "pauseTargetDeviceId": None, "pauseByDeviceName": None,
                    "reuseStream": False,
                })
                if dev_id and state["pauseTargetDeviceId"] == dev_id:
                    by_name = state["pauseByDeviceName"] or "another device"
                    reuse = bool(state["reuseStream"])
                    state["pauseTargetDeviceId"] = None
                    return response({"ok": True, "shouldPause": True, "handedOffTo": by_name, "preserveEncoding": reuse})
                active = state["active"]
                if active is None or active.get("deviceId") == dev_id or (now - active.get("updatedAt", 0)) > 12 or data.get("force"):
                    state["active"] = {
                        "itemId": data.get("itemId", ""),
                        "mediaSourceId": data.get("mediaSourceId", ""),
                        "title": data.get("title", ""),
                        "seriesName": data.get("seriesName"),
                        "positionSeconds": pos,
                        "durationSeconds": duration,
                        "isPlaying": bool(data.get("isPlaying", True)),
                        "deviceId": dev_id,
                        "deviceName": data.get("deviceName", "Another Device"),
                        "platform": data.get("platform", "unknown"),
                        "streamURL": stream_url,
                        "streamCodec": data.get("streamCodec", "h264"),
                        "updatedAt": now,
                    }
            if item_id and item_id != "playnow" and duration > 60 and pos > 0:
                self._track_playback(data, item_id, min(1, pos / duration), token, user_id, now)
            return response({"ok": True, "shouldPause": False})

        if p == "/api/handoff/takeover":
            new_dev_id = data.get("deviceId", "")
            new_dev_name = data.get("deviceName", "Another Device")
            new_platform = data.get("platform", "unknown")
            reuse_stream = bool(data.get("reuseStream", False))
            now = time.time()
            with self.lock:
                state = self.sessions.get(user_id, {})
                active = state.get("active")
                if not active or now - active["updatedAt"] > 60:
                    return response({"ok": False, "error": "no_active_session"}, 404)
                out = dict(active)
                if out.get("isPlaying"):
                    elapsed = max(0.0, min(15.0, now - out.get("updatedAt", now)))
                    out["positionSeconds"] = round(out.get("positionSeconds", 0) + elapsed, 2)
                old_dev_id = active.get("deviceId")
                if old_dev_id and old_dev_id != new_dev_id:
                    state["pauseTargetDeviceId"] = old_dev_id
                    state["pauseByDeviceName"] = new_dev_name
                    state["reuseStream"] = reuse_stream
                state["active"] = {
                    **out,
                    "deviceId": new_dev_id,
                    "deviceName": new_dev_name,
                    "platform": new_platform,
                    "updatedAt": now,
                }
                return response({"ok": True, "session": out})

        if p == "/api/handoff/clear":
            dev_id = data.get("deviceId", "")
            with self.lock:
                state = self.sessions.get(user_id, {})
                active = state.get("active")
                if active and (not dev_id or active.get("deviceId") == dev_id):
                    state["active"] = None
                return response({"ok": True})

        return response({"error": "not_found"}, 404)
