import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server.db import Store
from cinera_server.tmdb import TMDB


class TMDBTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.client = TMDB("test", Store(Path(folder.name) / "cinera.db"))

    def test_exact_matches_rank_by_votes_and_use_year_and_popularity(self):
        def row(media_id, year, votes, average, popularity):
            return {"id": media_id, "title": "Queen’s   Gambit", "release_date": f"{year}-01-01",
                    "vote_count": votes, "vote_average": average, "popularity": popularity}
        rows = [row(1, 2020, 400, 8.0, 40), row(2, 2020, 400, 7.0, 80),
                row(3, 2010, 1000, 8.0, 40), row(4, 2020, 10, 10, 100)]
        with patch.object(self.client, "_get", return_value={"results": rows}):
            self.assertEqual(self.client.resolve("movie", "Queen's Gambit", None)["tmdbId"], 3)
            self.assertEqual(self.client.resolve("movie", "Queen's Gambit", 2020)["tmdbId"], 2)
            self.assertIsNone(self.client.resolve("movie", "Queen's Gambit", 1980))
            self.assertEqual(self.client.resolve("movie", "Queen's Gambit", 2010)["tmdbId"], 3)

    def test_netflix_resolves_named_seasons_episodes_and_full_movies(self):
        examples = [
            ("Monster: The Lizzie Borden Story: Whack Job!", "tv", "Monster: The Lizzie Borden Story"),
            ("One Piece: East Blue", "tv", "ONE PIECE"),
            ("The Queen's Gambit: Openings", "tv", "The Queen's Gambit"),
            ("The Queen's Gambit", "tv", "The Queen's Gambit"),
            ("Avengers: Infinity War", "movie", "Avengers: Infinity War"),
        ]
        matches = {(kind, title.casefold()): {"id": i, "name": title, "media_type": kind}
                   for i, (_, kind, title) in enumerate(examples, 1)}

        def search(path, *, query):
            item = matches.get((path.split("/")[-1], query.casefold()))
            return {"results": [item] if item else []}

        with patch.object(self.client, "_get", side_effect=search) as request:
            for query, kind, title in examples:
                with self.subTest(query=query):
                    item = self.client.resolve_for_import("movie", query, None, source="netflix")
                    self.assertEqual((item["mediaType"], item["title"]), (kind, title))
            self.assertEqual(request.call_args.args, ("search/movie",))
            self.assertEqual(request.call_args.kwargs, {"query": "Avengers: Infinity War"})
            self.assertIsNone(self.client.resolve_for_import("movie", "One Piece: East Blue", None,
                                                             source="letterboxd"))

    def test_netflix_resolves_parenthesized_year_suffix(self):
        def search(path, *, query, **params):
            if path == "search/tv" and query == "Hunter X Hunter" and params.get("first_air_date_year") == 2011:
                return {"results": [{"id": 46298, "name": "Hunter x Hunter", "first_air_date": "2011-10-02",
                                     "media_type": "tv", "vote_count": 1800}]}
            return {"results": []}

        with patch.object(self.client, "_get", side_effect=search):
            item = self.client.resolve_for_import("tv", "Hunter X Hunter (2011)", None, source="netflix")
        self.assertEqual(item["tmdbId"], 46298)

    def test_seerr_search_percent_encodes_spaces_and_reserved_chars(self):
        with tempfile.TemporaryDirectory() as folder:
            client = TMDB("", Store(Path(folder) / "cinera.db"),
                          seerr_url="https://seerr.example", seerr_api_key="test")
            seen_urls = []

            def fake_open(req, timeout):
                seen_urls.append(req.full_url)
                return io.BytesIO(json.dumps({
                    "results": [{"id": 1402, "name": "The Walking Dead", "mediaType": "tv", "voteCount": 16000}]
                }).encode())

            with patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=fake_open):
                item = client.resolve("tv", "The Walking Dead", None)
            self.assertEqual(item["tmdbId"], 1402)
            self.assertEqual(seen_urls, ["https://seerr.example/api/v1/search?query=The%20Walking%20Dead&page=1"])
            self.assertNotIn("+", seen_urls[0])

    def test_isolated_timeout_and_rate_limit_do_not_open_breaker(self):
        limit = HTTPError("https://example.test", 429, "", None, None)
        replies = [TimeoutError(), limit, limit, limit, io.BytesIO(b'{"results": []}'),
                   io.BytesIO(b'{"results": []}')]
        with (patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=replies) as request,
              patch("cinera_server.tmdb.time.sleep") as delay):
            self.assertEqual(self.client._get("first"), {})
            self.assertEqual(self.client._get("second"), {})
            self.assertEqual(self.client._get("third"), {"results": []})
            self.assertEqual(self.client._get("fourth"), {"results": []})
        self.assertEqual(request.call_count, 6)
        self.assertEqual([call.args for call in delay.call_args_list], [(0.8,), (0.8,)])
        self.assertEqual(self.client.retry_at, float("-inf"))

    def test_breaker_resets_on_success_and_keeps_auth_backoff(self):
        unavailable = HTTPError("https://example.test", 503, "", None, None)
        unauthorized = HTTPError("https://example.test", 401, "", None, None)
        replies = [unavailable, TimeoutError(), io.BytesIO(b"{}"), unavailable,
                   TimeoutError(), unavailable, unauthorized]
        with (patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=replies) as request,
              patch("cinera_server.tmdb.time.monotonic", return_value=100) as clock):
            for i in range(6):
                self.client._get(str(i))
                self.assertEqual(self.client.retry_at, 110 if i == 5 else float("-inf"))
            self.client._get("blocked")
            self.assertEqual(request.call_count, 6)
            clock.return_value = 111
            self.client._get("auth")
            self.assertEqual(self.client.retry_at, 141)

    def test_credits_filter_guest_appearances_and_low_votes(self):
        def item(media_id, genre, votes=100):
            return {"id": media_id, "media_type": "tv", "genre_ids": [genre], "vote_count": votes}
        credits = {"cast": [item(1, 10767), item(2, 10763), item(3, 10764), item(4, 18, 39),
                            item(5, 18), item(6, 18)],
                   "crew": [{**item(5, 18), "job": "Director"},
                            {**item(5, 18), "job": "Writer"}]}
        with patch.object(self.client, "_get", side_effect=[credits, {"genres": []}]):
            items = self.client.person_credits(123)
        self.assertEqual([(row["tmdbId"], row["creditRoles"]) for row in items],
                         [(5, ["cast", "director", "writer"]), (6, ["cast"])])

    def test_enriched_metadata_from_both_routes_is_cached(self):
        for proxy in (False, True):
            with self.subTest(proxy=proxy), tempfile.TemporaryDirectory() as folder:
                store = Store(Path(folder) / "cinera.db")
                client = (TMDB("", store, seerr_url="https://seerr.example", seerr_api_key="test")
                          if proxy else TMDB("test", store))
                names = lambda key: [{"id": key, "name": f"Name {key}"}]
                common = {
                    "id": 30, "name": "Series", "genres": names(878), "networks": names(7),
                    "credits": {
                        "cast": [{"id": i, "name": str(i), "order": i} for i in range(9, 1, -1)],
                        "crew": [{"id": 11, "name": "Director", "job": "Director"},
                                 {"id": 12, "name": "Writer", "department": "Writing"},
                                 {"id": 13, "name": "Showrunner", "job": "Showrunner"},
                                 {"id": 14, "name": "Editor", "department": "Editing"}],
                    },
                }
                collection = {"id": 31, "name": "Franchise"}
                details = ({**common, "firstAirDate": "2023-01-01", "voteAverage": 8, "voteCount": 200,
                            "episodeRunTime": [43], "createdBy": names(4), "keywords": names(5),
                            "productionCompanies": names(6), "collection": collection} if proxy else
                           {**common, "first_air_date": "2023-01-01", "vote_average": 8, "vote_count": 200,
                            "episode_run_time": [43], "created_by": names(4), "keywords": {"results": names(5)},
                            "production_companies": names(6), "belongs_to_collection": collection})
                with patch("cinera_server.tmdb.urllib.request.urlopen",
                           return_value=io.BytesIO(json.dumps(details).encode())) as request:
                    item = client.metadata("tv", 30)
                    self.assertEqual(client.metadata("tv", 30), item)
                request.assert_called_once()
                url = urlsplit(request.call_args.args[0].full_url)
                self.assertEqual(url.path, "/api/v1/tv/30" if proxy else "/3/tv/30")
                self.assertEqual(parse_qs(url.query).get("append_to_response"),
                                 None if proxy else ["credits,keywords"])
                self.assertEqual(item["directors"], [{"id": 11, "name": "Director"}])
                self.assertEqual([writer["id"] for writer in item["writers"]], [12, 13])
                self.assertEqual([actor["id"] for actor in item["cast"]], [2, 3, 4, 5, 6, 7])
                for field, key in (("creators", 4), ("keywords", 5),
                                   ("productionCompanies", 6), ("networks", 7)):
                    self.assertEqual(item[field], names(key))
                self.assertEqual((item["collectionId"], item["collectionName"]), (31, "Franchise"))
                self.assertEqual((item["runtime"], item["voteAverage"], item["voteCount"]), (43, 8, 200))

    def test_candidate_pools_map_to_direct_and_seerr_endpoints(self):
        for proxy in (False, True):
            with self.subTest(proxy=proxy), tempfile.TemporaryDirectory() as folder:
                store = Store(Path(folder) / "cinera.db")
                client = (TMDB("", store, seerr_url="https://seerr.example", seerr_api_key="test")
                          if proxy else TMDB("test", store))
                film = {"id": 8, "title": "Example", "media_type": "movie",
                        "genre_ids": [878], "vote_count": 150}
                series = {"id": 8, "name": "Series", "mediaType": "tv",
                          "genreIds": [878], "voteCount": 200}
                requests = {}

                def open_fixture(request, timeout):
                    url = urlsplit(request.full_url)
                    path = url.path.removeprefix("/api/v1/" if proxy else "/3/")
                    self.assertNotIn(path, requests)
                    requests[path] = parse_qs(url.query)
                    if path == "person/10/combined_credits":
                        payload = {"cast": [film, series], "crew": [film]}
                    elif path.startswith(("genre/", "genres/")):
                        genre = [{"id": 878, "name": "Sci-Fi"}]
                        payload = genre if proxy else {"genres": genre}
                    else:
                        payload = {"results": [film, series]}
                    return io.BytesIO(json.dumps(payload).encode())

                with patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=open_fixture):
                    for _ in range(2):
                        credits = client.person_credits(10)
                        self.assertEqual([item["mediaType"] for item in credits], ["tv", "movie"])
                        found = client.discover("movie", genre_ids=[878], keyword_ids=[5], company_ids=[6])
                        self.assertEqual([(item["tmdbId"], item["genres"]) for item in found], [(8, ["Sci-Fi"])])
                        self.assertEqual([item["title"] for item in client.trending("tv")], ["Series"])
                if proxy:
                    self.assertEqual(requests["discover/movies"], {
                        "page": ["1"], "genre": ["878"], "keywords": ["5"], "studio": ["6"],
                        "voteAverageGte": ["5.8"], "voteCountGte": ["20"],
                    })
                    self.assertEqual(requests["discover/trending"],
                                     {"mediaType": ["tv"], "timeWindow": ["week"], "page": ["1"]})
                else:
                    self.assertEqual(requests["discover/movie"], {
                        "api_key": ["test"], "with_genres": ["878"], "with_keywords": ["5"],
                        "with_companies": ["6"], "vote_average.gte": ["5.8"], "vote_count.gte": ["20"],
                    })
                    self.assertIn("trending/tv/week", requests)
