import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server.db import Store
from cinera_server.tmdb import TMDB


class TMDBTests(unittest.TestCase):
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
