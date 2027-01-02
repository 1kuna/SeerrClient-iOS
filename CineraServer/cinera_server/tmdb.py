"""Shared, cached TMDB lookup and recommendation fetcher (with optional Seerr fallback)."""

from __future__ import annotations

import json
import re
import threading
import time
import urllib.parse
import urllib.request

from concurrent.futures import Future
from http.client import HTTPException
from urllib.error import HTTPError

from .db import Store, media_identity


class TMDB:
    def __init__(self, key: str, store: Store, *, seerr_url: str = "", seerr_api_key: str = ""):
        self.key = key
        self.store = store
        self.seerr_url = (seerr_url or "").rstrip("/")
        self.seerr_api_key = seerr_api_key or ""
        self.retry_at = float('-inf')
        self._failures = 0
        self._lock = threading.Lock()
        self._inflight = {}

    def _get(self, path: str, **params) -> dict:
        query = urllib.parse.urlencode(params)
        cache_key = f"tmdb:{path}?{query}"
        cached = self.store.cache_get(cache_key)
        if cached is not None:
            return cached
        with self._lock:
            pending = self._inflight.get(cache_key)
            if pending is None:
                if time.monotonic() < self.retry_at:
                    return {}
                self._inflight[cache_key] = Future()
        if pending is not None:
            return pending.result()
        try:
            # A previous lookup may have finished between the first cache read and the lock.
            cached = self.store.cache_get(cache_key)
            result = cached if cached is not None else self._fetch(path, params, query, cache_key)
        except Exception as exc:
            self._inflight[cache_key].set_exception(exc)
            raise
        else:
            self._inflight[cache_key].set_result(result)
            return result
        finally:
            with self._lock:
                del self._inflight[cache_key]

    def _fetch(self, path: str, params: dict, query: str, cache_key: str) -> dict:
        if self.key:
            url = f"https://api.themoviedb.org/3/{path}?{query}"
            url += "&" + urllib.parse.urlencode({"api_key": self.key})
            req = urllib.request.Request(url)
        elif self.seerr_url and self.seerr_api_key:
            seerr_path, seerr_params = self._map_seerr(path, params)
            if not seerr_path:
                return {}
            sq = urllib.parse.urlencode(seerr_params, quote_via=urllib.parse.quote, safe="")
            url = f"{self.seerr_url}/api/v1/{seerr_path}" + (f"?{sq}" if sq else "")
            req = urllib.request.Request(url, headers={"X-Api-Key": self.seerr_api_key})
        else:
            return {}
        for attempt in range(2):
            try:
                with urllib.request.urlopen(req, timeout=4) as response:
                    result = json.load(response)
            except HTTPError as exc:
                with self._lock:
                    if exc.code >= 500:
                        self._transport_failure()
                    else:
                        self._failures = 0
                        if exc.code in (401, 403):
                            self.retry_at = max(self.retry_at, time.monotonic() + 30)
                if exc.code == 429 and attempt == 0:
                    time.sleep(0.8)
                    continue
                return {}
            except (OSError, HTTPException):
                with self._lock:
                    self._transport_failure()
                return {}
            except ValueError:
                result = None
            with self._lock:
                self._failures = 0
            break
        if isinstance(result, list) and path.startswith("genre/"):
            result = {"genres": result}
        if not isinstance(result, dict):
            return {}
        self.store.cache_put(cache_key, result, ttl=6 * 3600 if path.startswith("trending/")
                             else 7 * 86400)
        return result

    def _transport_failure(self):
        self._failures += 1
        if self._failures >= 3:
            self.retry_at = max(self.retry_at, time.monotonic() + 10)
            self._failures = 0

    @staticmethod
    def _map_seerr(path: str, params: dict) -> tuple[str, dict]:
        if path.startswith("search/"):
            return "search", {"query": params.get("query", ""), "page": 1}
        if path == "movie/popular":
            return "discover/movies", {"page": 1}
        if path == "tv/popular":
            return "discover/tv", {"page": 1}
        if path == "genre/movie/list":
            return "genres/movie", {}
        if path == "genre/tv/list":
            return "genres/tv", {}
        if path.startswith("trending/"):
            return "discover/trending", {"mediaType": path.split("/")[1], "timeWindow": "week", "page": 1}
        if path.startswith("discover/"):
            kind = path.split("/")[1]
            keys = {"with_genres": "genre", "with_keywords": "keywords",
                    "vote_average.gte": "voteAverageGte", "vote_count.gte": "voteCountGte",
                    "with_companies": "studio"}
            query = {keys[key]: value for key, value in params.items() if key in keys}
            if kind == "tv":
                query.pop("studio", None)
            return f"discover/{'movies' if kind == 'movie' else 'tv'}", {"page": 1, **query}
        return path, {key: value for key, value in params.items() if key != "append_to_response"}

    @staticmethod
    def _item(kind: str, item: dict, genre_names=None) -> dict:
        date = (item.get("release_date") or item.get("first_air_date")
                or item.get("releaseDate") or item.get("firstAirDate") or "")
        genres = [genre["name"] for genre in (item.get("genres") or []) if isinstance(genre, dict) and genre.get("name")]
        raw_genre_ids = item.get("genre_ids") or item.get("genreIds") or [genre["id"] for genre in item.get("genres") or []
                                                    if isinstance(genre, dict) and "id" in genre]
        if genre_names and raw_genre_ids:
            genres = [genre_names[key] for key in raw_genre_ids if key in genre_names]
        return {"mediaType": kind, "tmdbId": item.get("id"),
                "title": item.get("title") or item.get("name"), "year": date[:4] or None,
                "releaseDate": date or None,
                "genres": genres, "genreIds": raw_genre_ids,
                "posterPath": item.get("poster_path") or item.get("posterPath"),
                "backdropPath": item.get("backdrop_path") or item.get("backdropPath"),
                "voteAverage": item.get("vote_average") if item.get("vote_average") is not None else item.get("voteAverage"),
                "voteCount": item.get("vote_count") if item.get("vote_count") is not None else item.get("voteCount"),
                "overview": item.get("overview"), "popularity": item.get("popularity")}

    @staticmethod
    def _title_key(title: str) -> str:
        punctuation = str.maketrans({"‘": "'", "’": "'", "“": '"', "”": '"',
                                     "–": "-", "—": "-"})
        normalized = " ".join(title.translate(punctuation).casefold().split())
        return re.sub(r"\s*:\s*", ": ", normalized)

    def resolve(self, kind: str, title: str, year: int | None) -> dict | None:
        params = {"query": title}
        if year:
            params["first_air_date_year" if kind == "tv" else "year"] = year
        results = self._get(f"search/{kind}", **params).get("results", [])
        matches = [self._item(kind, result) for result in results
                   if (result.get("media_type") or result.get("mediaType") or kind) == kind]
        title_key = self._title_key(title)
        exact = [item for item in matches if media_identity(item)[1].isdigit()
                 and self._title_key(item["title"] or "") == title_key
                 and (not year or str(year) == item["year"])]
        return max(exact, key=lambda item: (
            item["voteCount"] or 0,
            (item["popularity"] if year else item["voteAverage"]) or 0,
        ), default=None)

    def resolve_for_import(self, kind: str, title: str, year: int | None,
                           *, source: str | None = None) -> dict | None:
        match = self.resolve(kind, title, year)
        if match or source != "netflix":
            return match
        other_kind = "tv" if kind == "movie" else "movie"
        match = self.resolve(other_kind, title, year)
        if not match:
            year_match = re.match(r"^(.*?)\s*\(((?:19|20)\d{2})\)$", title)
            if year_match:
                base, parsed_year = year_match.group(1).strip(), int(year_match.group(2))
                match = self.resolve(kind, base, parsed_year) or self.resolve(other_kind, base, parsed_year)
        while not match and ":" in title:
            title = title.rsplit(":", 1)[0].rstrip()
            match = self.resolve("tv", title, year) or self.resolve("movie", title, year)
        return match

    @staticmethod
    def _named(rows: list[dict]) -> list[dict]:
        return list({row["id"]: {"id": row["id"], "name": row.get("name")}
                     for row in rows if row.get("id")}.values())

    def metadata(self, kind: str, tmdb_id: int) -> dict:
        item = self._get(f"{kind}/{tmdb_id}", append_to_response="credits,keywords")
        if not item:
            return {}
        credits = item.get("credits") or {}
        crew = credits.get("crew") or []
        cast = sorted(credits.get("cast") or [], key=lambda row: row.get("order") or 0)
        keywords = item.get("keywords") or []
        if isinstance(keywords, dict):
            keywords = keywords.get("keywords") or keywords.get("results") or []
        collection = item.get("belongs_to_collection") or item.get("collection") or {}
        episode_runtime = item.get("episode_run_time") or item.get("episodeRunTime") or []
        return {
            **self._item(kind, item),
            "directors": self._named([row for row in crew if row.get("job") == "Director"]),
            "writers": self._named([row for row in crew if row.get("department") == "Writing"
                                    or row.get("job") in {"Writer", "Screenplay", "Story", "Showrunner"}]),
            "creators": self._named(item.get("created_by") or item.get("createdBy") or []),
            "cast": self._named(cast)[:6],
            "keywords": self._named(keywords),
            "productionCompanies": self._named(item.get("production_companies")
                                                or item.get("productionCompanies") or []),
            "networks": self._named(item.get("networks") or []),
            "collectionId": collection.get("id"),
            "collectionName": collection.get("name"),
            "runtime": item.get("runtime") or next(iter(episode_runtime), None),
        }

    def _genre_names(self, kind: str) -> dict:
        return {genre["id"]: genre["name"]
                for genre in self._get(f"genre/{kind}/list").get("genres", [])}

    def _list(self, kind: str, path: str, **params) -> list[dict]:
        results = [row for row in self._get(path, **params).get("results", [])
                   if (row.get("media_type") or row.get("mediaType") or kind) == kind]
        if not results:
            return []
        names = self._genre_names(kind)
        return [self._item(kind, item, names) for item in results]

    def related(self, kind: str, tmdb_id: int) -> list[dict]:
        return self._list(kind, f"{kind}/{tmdb_id}/recommendations")

    def popular(self, kind: str) -> list[dict]:
        return self._list(kind, f"{kind}/popular")

    def person_credits(self, person_id: int) -> list[dict]:
        result = self._get(f"person/{person_id}/combined_credits")
        items, names = {}, {}
        creator_jobs = {"Director": "director", "Creator": "creator", "Showrunner": "creator",
                        "Writer": "writer", "Screenplay": "writer", "Story": "writer",
                        "Teleplay": "writer", "Novel": "writer", "Book": "writer"}
        for pool in ("cast", "crew"):
            for row in result.get(pool) or []:
                kind = row.get("media_type") or row.get("mediaType")
                if kind not in ("movie", "tv") or not row.get("id"):
                    continue
                item = self._item(kind, row)
                if ((item["voteCount"] or 0) < 40
                        or {10767, 10763, 10764}.intersection(item["genreIds"])):
                    continue
                if kind not in names:
                    names[kind] = self._genre_names(kind)
                if named_genres := [names[kind][key] for key in item["genreIds"] if key in names[kind]]:
                    item["genres"] = named_genres
                # Combined credits include acting and unrelated crew jobs for the same person.
                role = "cast" if pool == "cast" else creator_jobs.get(row.get("job"))
                if role is None and row.get("department") == "Writing":
                    role = "writer"
                identity = kind, row["id"]
                roles = set(items.get(identity, {}).get("creditRoles", []))
                if role:
                    roles.add(role)
                item["creditRoles"] = sorted(roles)
                items[identity] = item
        return sorted(items.values(), key=lambda item: item["voteCount"], reverse=True)

    def discover(self, kind: str, *, genre_ids=None, keyword_ids=None, company_ids=None) -> list[dict]:
        params = {"vote_average.gte": 5.8, "vote_count.gte": 20}
        for key, values in (("with_genres", genre_ids), ("with_keywords", keyword_ids),
                            ("with_companies", company_ids)):
            if values:
                params[key] = ",".join(sorted({str(value) for value in values}))
        results = self._list(kind, f"discover/{kind}", **params)
        # Seerr's TV discovery cannot query production companies.
        if company_ids and kind == "tv" and not self.key and self.seerr_url:
            expected = set(map(str, company_ids))
            results = [item for item in results if expected <= {
                str(company["id"]) for company in
                self.metadata(kind, item["tmdbId"]).get("productionCompanies", [])
            }]
        return results

    def trending(self, kind: str) -> list[dict]:
        return self._list(kind, f"trending/{kind}/week")
