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
        self.store.cache_put(cache_key, result, ttl=6 * 3600 if path.startswith("trending/")
                             else 7 * 86400)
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
        items = {}
        names = {}
        for row in [*(result.get("cast") or []), *(result.get("crew") or [])]:
            kind = row.get("media_type") or row.get("mediaType")
            if kind not in ("movie", "tv") or not row.get("id"):
                continue
            if kind not in names:
                names[kind] = self._genre_names(kind)
            items[kind, row["id"]] = self._item(kind, row, names[kind])
        return sorted(items.values(), key=lambda item: item.get("voteCount") or 0, reverse=True)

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
