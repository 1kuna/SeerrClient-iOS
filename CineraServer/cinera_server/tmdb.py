"""Shared, cached TMDB lookup and recommendation fetcher (with optional Seerr fallback)."""

from __future__ import annotations

import json
import time
import urllib.parse
import urllib.request

from urllib.error import HTTPError

from .db import Store


class TMDB:
    def __init__(self, key: str, store: Store, *, seerr_url: str = "", seerr_api_key: str = ""):
        self.key = key
        self.store = store
        self.seerr_url = (seerr_url or "").rstrip("/")
        self.seerr_api_key = seerr_api_key or ""
        self.retry_at = float('-inf')

    def _get(self, path: str, **params) -> dict:
        query = urllib.parse.urlencode(params)
        cache_key = f"tmdb:{path}?{query}"
        cached = self.store.cache_get(cache_key)
        if cached is not None:
            return cached
        if time.monotonic() < self.retry_at:
            return {}
        if self.key:
            url = f"https://api.themoviedb.org/3/{path}?{query}"
            url += "&" + urllib.parse.urlencode({"api_key": self.key})
            req = urllib.request.Request(url)
        elif self.seerr_url and self.seerr_api_key:
            seerr_path, seerr_params = self._map_seerr(path, params)
            if not seerr_path:
                return {}
            sq = urllib.parse.urlencode(seerr_params)
            url = f"{self.seerr_url}/api/v1/{seerr_path}" + (f"?{sq}" if sq else "")
            req = urllib.request.Request(url, headers={"X-Api-Key": self.seerr_api_key})
        else:
            return {}
        try:
            with urllib.request.urlopen(req, timeout=4) as response:
                result = json.load(response)
        except HTTPError as exc:
            if exc.code in (401, 403, 429) or exc.code >= 500:
                self.retry_at = time.monotonic() + 30
            return {}
        except (OSError, ValueError):
            self.retry_at = time.monotonic() + 30
            return {}
        if isinstance(result, list) and path.startswith("genre/"):
            result = {"genres": result}
        if not isinstance(result, dict):
            return {}
        self.store.cache_put(cache_key, result)
        return result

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
        return path, params

    @staticmethod
    def _item(kind: str, item: dict, genre_names=None) -> dict:
        date = (item.get("release_date") or item.get("first_air_date")
                or item.get("releaseDate") or item.get("firstAirDate") or "")
        genres = [genre["name"] for genre in item.get("genres", []) if isinstance(genre, dict) and genre.get("name")]
        raw_genre_ids = item.get("genre_ids") or item.get("genreIds") or []
        if genre_names and raw_genre_ids:
            genres = [genre_names[key] for key in raw_genre_ids if key in genre_names]
        return {"mediaType": kind, "tmdbId": item.get("id"),
                "title": item.get("title") or item.get("name"), "year": date[:4] or None,
                "releaseDate": date or None,
                "genres": genres,
                "posterPath": item.get("poster_path") or item.get("posterPath"),
                "backdropPath": item.get("backdrop_path") or item.get("backdropPath"),
                "voteAverage": item.get("vote_average") if item.get("vote_average") is not None else item.get("voteAverage"),
                "overview": item.get("overview")}

    def resolve(self, kind: str, title: str, year: int | None) -> dict | None:
        params = {"query": title}
        if year:
            params["first_air_date_year" if kind == "tv" else "year"] = year
        results = self._get(f"search/{kind}", **params).get("results", [])
        matches = [self._item(kind, result) for result in results
                   if not result.get("mediaType") or result.get("mediaType") == kind]
        exact = [item for item in matches
                 if (item["title"] or "").casefold() == title.casefold()
                 and (not year or str(year) == item["year"])]
        return exact[0] if len(exact) == 1 else None

    def metadata(self, kind: str, tmdb_id: int) -> dict:
        item = self._get(f"{kind}/{tmdb_id}")
        return self._item(kind, item) if item else {}

    def _list(self, kind: str, path: str) -> list[dict]:
        results = self._get(path).get("results", [])
        if not results:
            return []
        genres = self._get(f"genre/{kind}/list").get("genres", [])
        names = {genre["id"]: genre["name"] for genre in genres}
        return [self._item(kind, item, names) for item in results]

    def related(self, kind: str, tmdb_id: int) -> list[dict]:
        return self._list(kind, f"{kind}/{tmdb_id}/recommendations")

    def popular(self, kind: str) -> list[dict]:
        return self._list(kind, f"{kind}/popular")
