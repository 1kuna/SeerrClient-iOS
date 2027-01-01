"""Jellyfin, Radarr, Sonarr, Bazarr and optional Seerr API adapters."""

from __future__ import annotations

import json
import logging
import os
import re
import threading
import time
import urllib.parse
import urllib.request
from contextlib import nullcontext
from datetime import datetime, timezone
from itertools import groupby
from urllib.error import HTTPError

from . import playnow
from .db import timestamp
from .release_scorer import PRESETS, score_release


def request_json(url: str, *, method: str = "GET", headers=None, payload=None, timeout=10):
    headers = dict(headers or {})
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode()
    request = urllib.request.Request(url, data=data, method=method, headers=headers)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        body = response.read()
    return json.loads(body) if body else None


def jellyfin_headers(token: str) -> dict:
    return {"Authorization": f'MediaBrowser Client="Cinera", Device="Server", '
                             f'DeviceId="playnow", Version="1.0", Token="{token}"'}


def tmdb_id(item: dict) -> str:
    ids = item.get("ProviderIds") or {}
    return str(ids.get("Tmdb") or ids.get("tmdb") or "")


def norm_title(title: str) -> str:
    return " ".join(word for word in re.findall(r"[^\W_]+", (title or "").casefold())
                    if word not in ("the", "and"))


def matches_torrent(name: str, title: str, kind: str, year) -> bool:
    # Strip trailing video file extension before normalizing underscores so "_TS" stays a tag.
    stripped = re.sub(r"\.(?:mkv|mp4|m4v|avi|mov|webm|ts)$", "", (name or "").rstrip(), flags=re.I)
    # Preserve a year in brackets while dropping release groups and quality tags.
    release = re.sub(r"\[(\d{4})\]", r" \1 ", stripped.replace("_", "."))
    clean = norm_title(playnow.clean_release_title(release))
    if kind == "tv":
        matched = bool(re.fullmatch(
            re.escape(title) + r"(?: \d{4})?"
            r"(?: (?:s\d{1,3}(?:\s*e\d{1,4})*|season \d{1,3}|\d{1,3}x\d{1,4}|episode \d{1,4})\b.*)?",
            clean,
        ))
    else:
        matched = bool(re.fullmatch(re.escape(title) + r"(?: \d{4})?", clean))
    if not matched:
        return False
    # Check years beyond the title itself, even if a release group puts the
    # year after a quality tag. Digits inside the title are preserved.
    raw = norm_title(re.sub(r"\[[^\]]*\]", " ", release))
    years = re.findall(r"\b(?:19\d{2}|20\d{2})\b", raw[len(title):])
    return not years or (year is not None and set(years) == {str(year)})


def episode_numbers(episode):
    try:
        return int(episode["seasonNumber"]), int(episode["episodeNumber"])
    except (KeyError, TypeError, ValueError, OverflowError):
        return None


class APIError(Exception):
    def __init__(self, message: str, status: int):
        super().__init__(message)
        self.status = status


def watchlist_media_id(value) -> str:
    value = str(value or "")
    return value.lstrip("0") if value.isascii() and value.isdigit() else ""


class Services:
    def __init__(self):
        self.jellyfin_url = os.environ.get("JELLYFIN_URL", "").rstrip("/")
        self.token_cache = {}
        self.cache_lock = threading.Lock()
        self.completed_cache = (float('-inf'), [], [])
        self.tv_queue_lock = threading.Lock()
        self.tv_episode_checks = {}

    def jellyfin(self, path, token, **options):
        if not self.jellyfin_url:
            raise ValueError("Jellyfin URL not configured")
        return request_json(self.jellyfin_url + path, headers=jellyfin_headers(token), **options)

    def user(self, token: str) -> dict:
        now = time.monotonic()
        with self.cache_lock:
            self.token_cache = {key: value for key, value in self.token_cache.items()
                                if value[0] > now}
            cached = self.token_cache.get(token)
        if cached:
            return cached[1]
        user = self.jellyfin("/Users/Me", token, timeout=5)
        if not isinstance(user, dict) or not user.get("Id"):
            raise ValueError("Jellyfin did not return a user")
        with self.cache_lock:
            self.token_cache[token] = (now + 300, user)
        return user

    def validate_token(self, token: str) -> dict | None:
        if not token or any(character in token for character in '\r\n"'):
            return None
        try:
            user = self.user(token)
        except (OSError, ValueError):
            return None
        policy = user.get("Policy") or {}
        return {"id": str(user["Id"]), "name": user.get("Name", ""),
                "isAdmin": policy.get("IsAdministrator") is True,
                "canDelete": policy.get("EnableContentDeletion") is True}

    def jellyfin_items(self, token, kind=None, *, played_only=False):
        uid = urllib.parse.quote(str(self.user(token)["Id"]), safe="")
        item_types = {"movie": "Movie", "tv": "Series"}.get(kind, "Movie,Series")
        params = {"Recursive": "true", "IncludeItemTypes": item_types,
                  "Fields": "ProviderIds,Genres,ProductionYear,UserData"}
        if played_only:
            params["IsPlayed"] = "true"
        query = urllib.parse.urlencode(params)
        return self.jellyfin(f"/Users/{uid}/Items?{query}", token, timeout=3 if played_only else 8).get("Items", [])

    def played_library_ids(self, token):
        try:
            items = self.jellyfin_items(token, played_only=True)
            return {
                ("tv" if item["Type"] == "Series" else "movie", media_id)
                for item in items
                if item.get("Type") in ("Movie", "Series")
                and (item.get("UserData") or {}).get("Played") is True
                and (media_id := watchlist_media_id(tmdb_id(item)))
            }
        except (OSError, ValueError):
            return set()

    def jellyfin_match(self, token, kind, media_id, title=""):
        items = self.jellyfin_items(token, kind)
        match = next((item for item in items if media_id and tmdb_id(item) == str(media_id)), None)
        if not media_id and title:
            matches = [item for item in items if str(item.get("Name") or "").casefold()
                       == title.casefold()]
            match = matches[0] if len(matches) == 1 else None
        return match

    def reset_resume(self, token, item_id):
        uid = urllib.parse.quote(str(self.user(token)["Id"]), safe="")
        item = urllib.parse.quote(item_id, safe="")
        payload = {"PlaybackPositionTicks": 0, "Played": False}
        try:
            self.jellyfin(f"/Users/{uid}/Items/{item}/UserData", token,
                         method="POST", payload=payload, timeout=5)
            return
        except HTTPError as exc:
            if exc.code not in (404, 405, 501):
                raise
        try:
            self.jellyfin(f"/UserItems/{item}/UserData?userId={uid}", token,
                         method="POST", payload=payload, timeout=5)
            return
        except HTTPError as exc:
            if exc.code not in (404, 405, 501):
                raise
        path = f"/Users/{uid}/PlayedItems/{item}"
        self.jellyfin(path, token, method="POST", timeout=5)
        self.jellyfin(path, token, method="DELETE", timeout=5)

    def sync_watched(self, token, kind, media_id, item_id, watched):
        try:
            uid = urllib.parse.quote(str(self.user(token)["Id"]), safe="")
            if not item_id and media_id:
                match = self.jellyfin_match(token, kind, media_id)
                item_id = match.get("Id") if match else None
            if item_id:
                path = f"/Users/{uid}/PlayedItems/{urllib.parse.quote(str(item_id), safe='')}"
                self.jellyfin(path, token, method="POST" if watched else "DELETE", timeout=5)
        except (OSError, ValueError):
            pass

    @staticmethod
    def _watchlist_connection():
        return (os.environ.get("SEERR_URL", "").rstrip("/"), os.environ.get("SEERR_API_KEY", ""))

    def remove_from_watchlist(self, media_id, kind):
        base, key = self._watchlist_connection()
        media_id = watchlist_media_id(media_id)
        if not (base and key and media_id and kind in ("movie", "tv")):
            return
        try:
            request_json(f"{base}/api/v1/watchlist/{media_id}?mediaType={kind}", method="DELETE",
                         headers={"X-Api-Key": key}, timeout=3)
        except (OSError, ValueError):
            pass

    def remove_imported_from_watchlist(self, completed):
        base, key = self._watchlist_connection()
        if not (base and key and completed):
            return
        matches = set()
        page = 1
        try:
            while True:
                result = request_json(f"{base}/api/v1/discover/watchlist?page={page}",
                                      headers={"X-Api-Key": key}, timeout=3)
                for row in result.get("results", []):
                    identity = (watchlist_media_id(row.get("tmdbId")), row.get("mediaType"))
                    if identity in completed:
                        matches.add(identity)
                if matches == completed or page >= int(result.get("totalPages") or 1):
                    break
                page += 1
        except (OSError, ValueError, TypeError, AttributeError):
            pass
        # Read all pages first because deleting rows can shift later pages.
        for media_id, kind in matches:
            self.remove_from_watchlist(media_id, kind)

    def completion_details(self, token, item_id):
        try:
            uid = urllib.parse.quote(str(self.user(token)["Id"]), safe="")
            item = self.jellyfin(
                f"/Users/{uid}/Items/{urllib.parse.quote(str(item_id), safe='')}", token, timeout=5
            )
            kind = "tv" if item.get("Type") in ("Series", "Episode") else "movie"
            episode = {}
            if item.get("Type") == "Episode" and item.get("SeriesId"):
                episode = {"seasonNumber": item.get("ParentIndexNumber"),
                           "episodeNumber": item.get("IndexNumber")}
                series = urllib.parse.quote(str(item["SeriesId"]), safe="")
                item = self.jellyfin(f"/Users/{uid}/Items/{series}", token, timeout=5)
            return {"tmdbId": tmdb_id(item), "mediaType": kind,
                    "genres": item.get("Genres") or [], "year": item.get("ProductionYear"), **episode}
        except (OSError, ValueError):
            return {}

    @staticmethod
    def arr(kind: str, path: str, **options):
        service = "SONARR" if kind == "tv" else "RADARR"
        base = os.environ.get(f"{service}_URL", "").rstrip("/")
        key = os.environ.get(f"{service}_API_KEY", "")
        if not base or not key:
            raise APIError(f"{service.title()} API is not configured", 503)
        return request_json(base + "/api/v3/" + path, headers={"X-Api-Key": key}, **options)

    def completed(self):
        now = time.monotonic()
        with self.cache_lock:
            when, names, ids = self.completed_cache
        if now - when < 15:
            return names, ids
        names, ids = [], []
        if playnow.QBIT_URL:
            try:
                names = [item["name"] for item in playnow.qbit_get("/api/v2/torrents/info")
                         if item.get("name") and float(item.get("progress") or 0) >= 0.999]
            except (OSError, ValueError):
                pass
        for kind, endpoint in (("movie", "movie"), ("tv", "series")):
            try:
                for item in self.arr(kind, endpoint):
                    complete = (item.get("statistics") or {}).get("episodeFileCount") if kind == "tv" else item.get("hasFile")
                    if complete and item.get("tmdbId"):
                        ids.append(f"{kind}-{item['tmdbId']}")
            except (APIError, OSError, ValueError):
                pass
        with self.cache_lock:
            self.completed_cache = (now, names, ids)
        return names, ids

    def library_ids(self, token):
        _, ids = self.completed()
        try:
            items = self.jellyfin_items(token)
        except (OSError, ValueError):
            return ids
        return [*ids, *({"tmdbId": tmdb_id(item),
                         "mediaType": "tv" if item.get("Type") == "Series" else "movie"}
                        for item in items if tmdb_id(item))]

    def _ensure_tv_series(self, data, tmdb, tvdb):
        rows = self.arr("tv", "series")
        series = next((item for item in rows if tvdb and str(item.get("tvdbId")) == str(tvdb)), None)
        if series is None:
            series = next((item for item in rows if tmdb and str(item.get("tmdbId")) == str(tmdb)), None)
        if series is None:
            if not tvdb and not tmdb:
                raise APIError("Series not found in Sonarr lookup", 404)
            term = f"tvdb:{tvdb}" if tvdb else f"tmdb:{tmdb}"
            found = self.arr("tv", "series/lookup?" + urllib.parse.urlencode({"term": term}))
            if not found:
                raise APIError("Series not found in Sonarr lookup", 404)
            candidate = found[0]
            roots = self.arr("tv", "rootfolder")
            profile = data.get("profileId")
            if not profile:
                profiles = self.arr("tv", "qualityprofile")
                compact = next((item for item in profiles if "4k compact" in item.get("name", "").lower()), None)
                profile = (compact or profiles[0])["id"] if profiles else 1
            add = {key: candidate.get(key) for key in ("title", "tvdbId", "titleSlug")}
            add.update(images=candidate.get("images") or [], qualityProfileId=int(profile),
                       seasons=[{"seasonNumber": season["seasonNumber"], "monitored": False}
                                for season in candidate.get("seasons", [])],
                       rootFolderPath=roots[0]["path"] if roots else "/data/media/tv",
                       monitored=True, seasonFolder=True,
                       addOptions={"monitor": "none", "searchForMissingEpisodes": False,
                                   "searchForCutoffUnmetEpisodes": False})
            series = self.arr("tv", "series", method="POST", payload=add, timeout=15)
        return series

    def _tv_episodes(self, sid):
        episodes = self.arr("tv", f"episode?seriesId={sid}")
        if not episodes:
            time.sleep(1.2)
            episodes = self.arr("tv", f"episode?seriesId={sid}")
        return episodes

    def download_episodes(self, store, data: dict, *, legacy=False) -> dict:
        tmdb = positive_id(data.get("tmdbId"), "tmdbId", optional=legacy)
        tvdb = positive_id(data.get("tvdbId"), "tvdbId", optional=True)
        if any(data.get(field) is not None and not isinstance(data[field], str)
               for field in ("title", "posterPath")):
            raise APIError("Invalid title or posterPath", 400)
        wanted, seasons = tv_selection(data, legacy)
        with self.tv_queue_lock:
            series = self._ensure_tv_series(data, tmdb, tvdb)
            sid = int(series["id"])
            episodes = self._tv_episodes(sid)
            now = datetime.now(timezone.utc)
            allow_unknown = not any(ep.get("airDateUtc") or ep.get("airDate") for ep in episodes)
            matches = []
            for episode in episodes:
                numbers = episode_numbers(episode)
                if numbers is None:
                    continue
                season, _ = numbers
                if wanted:
                    if numbers not in wanted:
                        continue
                else:
                    selected = season in seasons if seasons else season > 0
                    if not selected or not episode_aired(episode, now, allow_unknown):
                        continue
                matches.append(episode)
            if wanted and not matches:
                raise APIError("Matching episodes not found in Sonarr", 404)

            existing = store.tv_queue_rows(series_id=sid)
            queue_active = any(row["status"] in ("queued", "searching", "downloading") for row in existing)
            # Keep direct manual searches compatible outside the sequential queue.
            if legacy and len(wanted) == 1 and not queue_active:
                self._monitor_tv_episodes([matches[0]["id"]], True)
                self._search_tv_episode(matches[0]["id"])
                return {"ok": True, "seriesId": sid, "episodeCount": 1}

            tmdb = tmdb or int(series.get("tmdbId") or 0)
            tmdb = tmdb or next((row["tmdb_id"] for row in existing if row["tmdb_id"]), 0)
            title = data.get("title") or series.get("title") or (existing[0]["title"] if existing else str(sid))
            poster = data.get("posterPath")
            if poster is None and existing:
                poster = next((row["poster_path"] for row in existing if row["poster_path"]), None)
            missing = [ep for ep in matches if not ep.get("hasFile")]
            requested = store.enqueue_tv_episodes(sid, tmdb, title, poster, missing)
            started = None
            if requested:
                rows = store.tv_queue_rows(series_id=sid)
                with playnow.state_lock:
                    torrents = playnow.queue_torrents()
                started = advance_tv_show(store, self, rows, torrents, episodes, allow_overlap=False)
                updated = {row["sonarr_episode_id"]: row for row in store.tv_queue_rows(series_id=sid)}
                requested = [updated[row["sonarr_episode_id"]] for row in requested]
            result = {"ok": True, "seriesId": sid, "tmdbId": tmdb, "queuedCount": len(requested),
                      "startedEpisode": started, "episodes": [tv_episode_status(row) for row in requested]}
            if legacy:
                result["episodeCount"] = len(matches)
            return result

    def _monitor_tv_episodes(self, ids, monitored, **options):
        self.arr("tv", "episode/monitor", method="PUT",
                 payload={"episodeIds": ids, "monitored": monitored}, **options)

    def _search_tv_episode(self, episode_id, **options):
        self.arr("tv", "command", method="POST",
                 payload={"name": "EpisodeSearch", "episodeIds": [episode_id]}, **options)

    def cancel_tv_queue(self, store, data):
        tmdb = positive_id(data.get("tmdbId"), "tmdbId", optional=True)
        sid = positive_id(data.get("seriesId"), "seriesId", optional=True)
        if tmdb is None and sid is None:
            raise APIError("A tmdbId or seriesId is required", 400)
        with self.tv_queue_lock:
            rows = store.tv_queue_rows(tmdb, series_id=sid)
            ids = [row["sonarr_episode_id"] for row in rows if row["status"] in ("queued", "searching")]
            if ids:
                try:
                    self._monitor_tv_episodes(ids, False, timeout=3)
                except (APIError, OSError, ValueError):
                    logging.warning("Could not unmonitor cancelled TV episodes")
            store.clear_tv_queue(tmdb_id=tmdb, series_id=sid)
        return {"ok": True}

    def smart_download(self, data: dict) -> dict:
        kind = data.get("mediaType", "movie")
        if kind not in ("movie", "tv"):
            raise ValueError("Unknown mediaType")
        id_key = "episodeId" if kind == "tv" else "movieId"
        item_id = data.get(id_key)
        if item_id is None and kind == "movie" and data.get("tmdbId"):
            item = next((row for row in self.arr(kind, "movie")
                         if str(row.get("tmdbId")) == str(data["tmdbId"])), None)
            item_id = item["id"] if item else None
        if isinstance(item_id, bool) or not str(item_id).isdigit() or int(item_id) < 1:
            raise ValueError(f"A managed {id_key} is required")
        preset, prefer_hdr = data.get("preset", "4k_compact"), data.get("preferHdr", True)
        if preset not in PRESETS or not isinstance(prefer_hdr, bool):
            raise ValueError("Invalid release preferences")
        releases = self.arr(kind, f"release?{id_key}={int(item_id)}", timeout=90)
        eligible = []
        for release in releases:
            if release.get("rejected") or release.get("rejections"):
                continue
            if not release.get("guid") or release.get("indexerId") is None:
                continue
            try:
                rating = score_release(release, preset, prefer_hdr)
            except (ValueError, TypeError, OverflowError):
                continue
            if not rating["blocked"]:
                eligible.append((rating, release))
        for rating, release in sorted(eligible, key=lambda entry: entry[0]["score"], reverse=True):
            grab = {key: release[key] for key in ("guid", "indexerId")}
            try:
                self.arr(kind, "release", method="POST", payload=grab, timeout=20)
            except HTTPError as exc:
                # Retry only explicit validation rejections. A timeout or HTTP
                # 5xx leaves the status of the grab uncertain.
                if exc.code in (400, 404, 422):
                    continue
                raise
            return {"ok": True, "grabbed": True, "release": rating}
        return {"ok": False, "grabbed": False, "error": "No eligible release could be grabbed"}

    def subtitles(self):
        url = os.environ.get("BAZARR_URL", "").rstrip("/")
        key = os.environ.get("BAZARR_API_KEY", "")
        if not url or not key:
            return {"configured": False, "available": False}
        try:
            result = request_json(url + "/api/system/status", headers={"X-API-KEY": key}, timeout=5)
            version = (result.get("data") or {}).get("bazarr_version") if isinstance(result, dict) else None
            return {"configured": True, "available": True, "version": version}
        except (OSError, ValueError):
            return {"configured": True, "available": False}

    def delete(self, store, token: str, data: dict) -> dict:
        kind = "tv" if str(data.get("mediaType") or "").lower() == "tv" else "movie"
        title = str(data.get("title") or "").strip()
        media_id = str(data.get("tmdbId") or "").strip()
        movie_year = None
        deleted = {"arr": False, "qbit": 0, "seerr": False, "jellyfinRefreshed": False}

        try:
            match = self.jellyfin_match(token, kind, media_id, title)
            if match:
                movie_year = match.get("ProductionYear")
                user = self.user(token)
                play = match.get("UserData") or {}
                pct = float(play.get("PlayedPercentage") or (100 if play.get("Played") else 0))
                store.record({"ts": timestamp(), "source": "library_delete", "userId": user["Id"],
                              "username": user.get("Name", ""), "itemId": match.get("Id"),
                              "tmdbId": tmdb_id(match) or media_id, "mediaType": kind,
                              "title": match.get("Name") or title, "year": match.get("ProductionYear"),
                              "genres": match.get("Genres") or [], "watchedPercent": round(pct, 1),
                              "completed": bool(play.get("Played")) or pct >= 85,
                              "playCount": int(play.get("PlayCount") or 0),
                              "lastPlayedDate": play.get("LastPlayedDate")})
        except (OSError, ValueError):
            if self.jellyfin_url:
                raise APIError("Could not preserve Jellyfin watch history before deletion", 502)

        endpoint = "series" if kind == "tv" else "movie"
        try:
            with self.tv_queue_lock if kind == "tv" else nullcontext():
                queued = store.tv_queue_rows(int(media_id)) if kind == "tv" and watchlist_media_id(media_id) else []
                if queued:
                    store.clear_tv_queue(tmdb_id=int(media_id))
                rows = self.arr(kind, endpoint)
                match = next((item for item in rows if media_id and str(item.get("tmdbId")) == media_id), None)
                if match is None and queued:
                    series_ids = {row["series_id"] for row in queued}
                    candidates = [item for item in rows if item.get("id") in series_ids]
                    match = candidates[0] if len(candidates) == 1 else None
                if not media_id and title and norm_title(title):
                    matches = [item for item in rows if norm_title(item.get("title")) == norm_title(title)]
                    match = matches[0] if len(matches) == 1 else None
                if match:
                    movie_year = match.get("year") or movie_year
                    query = "deleteFiles=true" + ("&addImportExclusion=false" if kind == "movie" else "")
                    self.arr(kind, f"{endpoint}/{int(match['id'])}?{query}", method="DELETE", timeout=15)
                    if kind == "tv":
                        store.clear_tv_queue(series_id=int(match["id"]))
                    deleted["arr"] = True
        except APIError:
            pass
        except (OSError, ValueError):
            deleted["arrError"] = "Library manager deletion failed"

        if playnow.QBIT_URL and title and norm_title(title):
            try:
                clean = norm_title(title)
                hashes = []
                for item in playnow.qbit_get("/api/v2/torrents/info"):
                    if matches_torrent(item.get("name") or "", clean, kind, movie_year):
                        hashes.append(item["hash"])
                if hashes:
                    if not playnow.qbit_post("/api/v2/torrents/delete",
                                            {"hashes": "|".join(hashes), "deleteFiles": "true"}):
                        raise OSError("Torrent deletion failed")
                    deleted["qbit"] = len(hashes)
            except (OSError, ValueError):
                deleted["qbitError"] = "Torrent deletion failed"

        seerr_url = os.environ.get("SEERR_URL", "").rstrip("/")
        seerr_key = os.environ.get("SEERR_API_KEY", "")
        if seerr_url and seerr_key and media_id.isdigit():
            try:
                headers = {"X-Api-Key": seerr_key}
                result = request_json(f"{seerr_url}/api/v1/{kind}/{media_id}", headers=headers)
                info = result.get("mediaInfo") or {}
                if info.get("id"):
                    request_json(f"{seerr_url}/api/v1/media/{int(info['id'])}",
                                 method="DELETE", headers=headers)
                    deleted["seerr"] = True
            except (OSError, ValueError):
                deleted["seerrError"] = "Seerr deletion failed"
        try:
            self.jellyfin("/Library/Refresh", token, method="POST", timeout=8)
            deleted["jellyfinRefreshed"] = True
        except (OSError, ValueError):
            deleted["jellyfinError"] = "Jellyfin refresh failed"
        with self.cache_lock:
            self.completed_cache = (float('-inf'), [], [])
        return {"ok": True, "deleted": deleted}


def positive_id(value, field, *, optional=False):
    if value is None and optional:
        return None
    if isinstance(value, bool) or not str(value).isascii() or not str(value).isdigit():
        raise APIError(f"A valid {field} is required", 400)
    number = int(value)
    if not 0 < number < 2**63:
        raise APIError(f"A valid {field} is required", 400)
    return number


def tv_selection(data, legacy):
    episodes = data.get("episodes")
    seasons = data.get("seasons")
    mode = data.get("mode")
    if episodes is not None:
        if not isinstance(episodes, list) or seasons is not None or mode is not None:
            raise APIError("Select episodes, seasons, or mode all", 400)
        wanted = {episode_numbers(ep) for ep in episodes}
        wanted.discard(None)
        if wanted:
            return wanted, set()
    elif not legacy:
        if isinstance(seasons, list) and seasons and mode is None:
            selected = {0 if type(season) is int and season == 0 else positive_id(season, "season")
                        for season in seasons}
            return set(), selected
        if mode == "all" and seasons is None:
            return set(), set()
    raise APIError("No episodes specified", 400)


def episode_aired(episode, now, allow_unknown):
    utc = episode.get("airDateUtc")
    if utc:
        try:
            aired = datetime.fromisoformat(utc[:-1] + "+00:00" if utc.endswith("Z") else utc)
            return aired.replace(tzinfo=aired.tzinfo or timezone.utc) <= now
        except (TypeError, ValueError):
            pass
    date = episode.get("airDate")
    return date <= now.date().isoformat() if date else allow_unknown


def tv_episode_code(row):
    return f"S{row['season_number']:02d}E{row['episode_number']:02d}"


def matched_tv_torrents(title, active_torrents):
    """Map episode numbers to the best available torrent or season pack file."""
    title = norm_title(title)
    if not title:
        return {}
    matched = {}
    for torrent in active_torrents:
        name = torrent.get("name") or torrent.get("displayTitle") or ""
        # Sonarr releases can include a year even when its display title omits it.
        release = norm_title(name)
        year = re.match(re.escape(title) + r" ((?:19|20)\d{2})\b", release)
        if not matches_torrent(name, title, "tv", year[1] if year else None):
            continue
        files = torrent.get("episodeFiles")
        candidates = files if files else [{**torrent, "numbers": playnow.release_episode_numbers(name)}]
        for file in candidates:
            for numbers in file["numbers"]:
                current = matched.get(numbers, {})
                if not current or (bool(file.get("readyToStart")), file.get("progress", 0)) > (
                        bool(current.get("readyToStart")), current.get("progress", 0)):
                    matched[numbers] = file
    return matched


def tv_episode_status(row, torrent=None):
    torrent = torrent or {}
    status = "downloading" if torrent and row["status"] == "searching" else row["status"]
    return {
        "seasonNumber": row["season_number"],
        "episodeNumber": row["episode_number"],
        "code": tv_episode_code(row),
        "title": row["episode_title"],
        "status": status,
        "progress": 1.0 if status == "completed" else torrent.get("progress", 0.0),
        "dlspeed": torrent.get("dlspeed", 0) if status != "completed" else 0,
        "eta": torrent.get("eta"),
        "readyToStart": bool(torrent.get("readyToStart")),
        "streamPath": torrent.get("streamPath"),
        "hash": torrent.get("hash"),
    }


def grouped_tv_queues(store, active_torrents):
    queues = []
    for sid, group in groupby(store.tv_queue_rows(), key=lambda row: row["series_id"]):
        rows = list(group)
        show = rows[0]
        matched = matched_tv_torrents(show["title"], active_torrents)
        episodes = [tv_episode_status(row, matched.get((row["season_number"], row["episode_number"])))
                    for row in rows]
        active = [ep for ep in episodes if ep["status"] in ("searching", "downloading")]
        current = active[0] if active else {}
        queues.append({
            "tmdbId": show["tmdb_id"],
            "seriesId": sid,
            "title": show["title"],
            "posterPath": next((row["poster_path"] for row in rows if row["poster_path"]), None),
            "totalEpisodes": len(episodes),
            "completedEpisodes": sum(ep["status"] == "completed" for ep in episodes),
            "downloadingEpisodes": len(active),
            "queuedEpisodes": sum(ep["status"] == "queued" for ep in episodes),
            "failedEpisodes": sum(ep["status"] == "failed" for ep in episodes),
            "overallProgress": sum(ep["progress"] for ep in episodes) / len(episodes),
            "currentEpisodeCode": current.get("code"),
            "currentEpisodeTitle": current.get("title"),
            "currentProgress": current.get("progress", 0.0),
            "dlspeed": current.get("dlspeed", 0),
            "eta": current.get("eta"),
            "readyToStart": current.get("readyToStart", False),
            "streamPath": current.get("streamPath"),
            "playNowHash": current.get("hash"),
            "episodes": episodes,
        })
    return queues


def advance_tv_show(store, services, rows, active_torrents, episodes, *, allow_overlap=True):
    now = time.time()
    matched = matched_tv_torrents(rows[0]["title"], active_torrents or ())
    by_id = {ep["id"]: ep for ep in episodes or ()}
    pending, in_flight = [], []

    def update(row, status, started_at=None):
        store.update_tv_episode_status(row["series_id"], row["season_number"], row["episode_number"],
                                       status, started_at)

    for row in rows:
        numbers = row["season_number"], row["episode_number"]
        torrent = matched.get(numbers)
        status = row["status"]
        episode = by_id.get(row["sonarr_episode_id"], {})
        if status == "completed":
            continue
        if episode.get("hasFile"):
            update(row, "completed")
        elif status == "queued":
            pending.append((row, torrent))
        elif status in ("searching", "downloading"):
            if torrent:
                update(row, "downloading")
                in_flight.append(torrent)
            else:
                since = row["search_started_at"] or row["updated_at"]
                if active_torrents is not None and episode and now - since > 90:
                    update(row, "failed")
                else:
                    in_flight.append(None)

    if not pending and not in_flight:
        if all(row["status"] in ("completed", "failed") and now - row["updated_at"] >= 90 for row in rows):
            store.clear_tv_queue(series_id=rows[0]["series_id"])
        return None

    window_open = not in_flight or (allow_overlap and len(in_flight) == 1
                                   and (in_flight[0] or {}).get("progress", 0) >= 0.80)
    if pending and window_open and episodes and active_torrents is not None:
        row, torrent = pending[0]
        if torrent:
            update(row, "downloading")
        else:
            episode_id = row["sonarr_episode_id"]
            services._monitor_tv_episodes([episode_id], True, timeout=3)
            # A lost response can still mean Sonarr accepted the command.
            update(row, "searching", now)
            services._search_tv_episode(episode_id, timeout=3)
        return tv_episode_code(row)
    return None


def advance_tv_queues(store, services, active_torrents):
    series_ids = {row["series_id"] for row in store.tv_queue_rows()}
    for sid in sorted(series_ids):
        with services.tv_queue_lock:
            rows = store.tv_queue_rows(series_id=sid)
            if not rows:
                continue
            try:
                now = time.monotonic()
                checked, episodes = services.tv_episode_checks.get(sid, (float("-inf"), None))
                if any(row["status"] not in ("completed", "failed") for row in rows) and now - checked >= 15:
                    services.tv_episode_checks[sid] = (now, None)
                    episodes = services.arr("tv", f"episode?seriesId={sid}", timeout=3)
                    services.tv_episode_checks[sid] = (now, episodes)
                advance_tv_show(store, services, rows, active_torrents, episodes)
            except (APIError, KeyError, OSError, TypeError, ValueError) as exc:
                logging.warning("TV queue update failed for series %s (%s)", sid, type(exc).__name__)
    for sid in services.tv_episode_checks.keys() - series_ids:
        del services.tv_episode_checks[sid]
