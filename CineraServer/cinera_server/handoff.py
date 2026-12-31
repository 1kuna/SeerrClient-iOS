"""PlayNow handoff session and completion events."""

import math
import threading
import time

from .db import timestamp


def response(payload, status=200):
    return payload, status


class Handoff:
    def __init__(self, store, services):
        self.store = store
        self.services = services
        self.lock = threading.Lock()
        self.state = {"active": None, "pauseTargetDeviceId": None, "pauseByDeviceName": None,
                      "pauseSeq": 0, "reuseStream": False}
        self.completions = set()

    def _complete(self, data, item_id, progress, token):
        with self.lock:
            if item_id in self.completions:
                return
            self.completions.add(item_id)
        try:
            extra = self.services.completion_details(token, item_id)
            self.store.record({
                "ts": timestamp(), "source": "watched_complete", "itemId": item_id,
                "title": data.get("seriesName") or data.get("title") or "",
                "episodeTitle": data.get("title") if data.get("seriesName") else None,
                "mediaType": "tv" if data.get("seriesName") else "movie",
                "watchedPercent": round(progress * 100, 1), "completed": True,
                **extra,
            })
        except Exception:
            with self.lock:
                self.completions.discard(item_id)
            raise

    def current(self):
        now = time.time()
        with self.lock:
            active = self.state["active"]
            if not active or now - active["updatedAt"] > 60:
                return {"active": None, "serverTime": now}
            out = dict(active)
            if out["isPlaying"]:
                elapsed = max(0.0, min(15.0, now - out["updatedAt"]))
                out["positionSeconds"] = round(out["positionSeconds"] + elapsed, 2)
            return {"active": out, "serverTime": now}

    def post(self, p, data, token):
        if p == "/api/handoff/heartbeat":
            dev_id = data.get("deviceId", "")
            pos = float(data.get("positionSeconds") or 0)
            duration = float(data.get("durationSeconds") or 0)
            if not math.isfinite(pos) or not math.isfinite(duration):
                raise ValueError("Invalid playback position or duration")
            now = time.time()
            with self.lock:
                if dev_id and self.state["pauseTargetDeviceId"] == dev_id:
                    by_name = self.state["pauseByDeviceName"] or "another device"
                    reuse = bool(self.state["reuseStream"])
                    self.state["pauseTargetDeviceId"] = None
                    return response({"ok": True, "shouldPause": True, "handedOffTo": by_name, "preserveEncoding": reuse})
                active = self.state["active"]
                if active is None or active.get("deviceId") == dev_id or (now - active.get("updatedAt", 0)) > 12 or data.get("force"):
                    self.state["active"] = {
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
                        "streamURL": data.get("streamURL"),
                        "streamCodec": data.get("streamCodec", "h264"),
                        "updatedAt": now,
                    }
            item_id = str(data.get("itemId") or "")
            if item_id and item_id != "playnow" and duration > 60 and pos / duration >= 0.85:
                self._complete(data, item_id, pos / duration, token)
            return response({"ok": True, "shouldPause": False})

        if p == "/api/handoff/takeover":
            new_dev_id = data.get("deviceId", "")
            new_dev_name = data.get("deviceName", "Another Device")
            new_platform = data.get("platform", "unknown")
            reuse_stream = bool(data.get("reuseStream", False))
            now = time.time()
            with self.lock:
                active = self.state["active"]
                if not active:
                    return response({"ok": False, "error": "no_active_session"}, 404)
                out = dict(active)
                if out.get("isPlaying"):
                    elapsed = max(0.0, min(15.0, now - out.get("updatedAt", now)))
                    out["positionSeconds"] = round(out.get("positionSeconds", 0) + elapsed, 2)
                old_dev_id = active.get("deviceId")
                if old_dev_id and old_dev_id != new_dev_id:
                    self.state["pauseTargetDeviceId"] = old_dev_id
                    self.state["pauseByDeviceName"] = new_dev_name
                    self.state["pauseSeq"] += 1
                    self.state["reuseStream"] = reuse_stream
                self.state["active"] = {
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
                active = self.state["active"]
                if active and (not dev_id or active.get("deviceId") == dev_id):
                    self.state["active"] = None
                return response({"ok": True})

        return response({"error": "not_found"}, 404)
