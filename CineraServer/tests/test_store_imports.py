import json
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server.db import Store
from cinera_server.importers import import_history
from cinera_server.tmdb import TMDB


class StoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / "cinera.db"

    def test_enriching_completed_watch_updates_store_version(self):
        store = Store(self.path)
        event_id = store.record_event({"source": "watched_complete", "title": "Legacy",
                                       "mediaType": "movie", "completed": True})
        version = store.version
        store.enrich_event(event_id, {"tmdbId": "121", "mediaType": "movie"})
        self.assertGreater(store.version, version)
        self.assertEqual(store.history()["watchedTmdbIds"], [121])

    def test_legacy_migration_preserves_order_and_progress(self):
        history = self.root / "watch_history.jsonl"
        entries = [{"source": "watched_complete", "tmdbId": "21", "watchedPercent": 85},
                   {"source": "manual_watched", "tmdbId": "21", "watched": False},
                   {"source": "library_delete", "tmdbId": 25, "completed": True}]
        history.write_text("\n".join(json.dumps(row) for row in entries) + "\ntruncated\n")
        progress = {"hash": {"positionSeconds": 55, "updatedAt": time.time()}}
        (self.root / "playnow_progress.json").write_text(json.dumps(progress))
        with self.assertLogs(level="WARNING"):
            store = Store(self.path)
        self.assertEqual(store.history()["entries"], entries)
        self.assertEqual(store.history()["watchedTmdbIds"], [25])
        self.assertEqual(store.progress(), progress)
        history.write_text(json.dumps({"tmdbId": "99", "played": True}))
        restarted = Store(self.path)
        self.assertEqual(restarted.history()["entries"], entries)
        self.assertEqual(restarted.progress(), progress)

    def test_remove_progress_matches_hash_id_and_normalized_title(self):
        store = Store(self.path)

        for key, entry in {
            "legacy-hash": {"hash": "ABCDEF"},
            "id": {"tmdbId": "42"},
            "legacy title": {},
            "another": {"tmdbId": 43, "title": "Different Title"},
        }.items():
            store.save_progress(key, {**entry, "updatedAt": time.time()})
        store.delete_progress(torrent_hash="abcdef", tmdb_id=42, title="  Legacy   TITLE ")
        self.assertEqual(set(store.progress()), {"another"})

    def test_device_and_progress_are_persistent_and_isolated(self):
        store = Store(self.path)
        self.assertEqual(store.preference("display")["hdr"], "auto")
        store.save_preference("display", "on")
        now = time.time()
        store.save_progress("hash", {"updatedAt": now, "positionSeconds": 40})
        store.save_progress("hash", {"updatedAt": now - 20, "positionSeconds": 20})
        store.save_progress("old", {"updatedAt": now - 15 * 86400})
        restarted = Store(self.path)
        self.assertEqual(restarted.preference("display")["hdr"], "on")
        self.assertEqual(restarted.preference("other")["hdr"], "auto")
        self.assertEqual(set(restarted.progress()), {"hash"})
        self.assertEqual(restarted.progress()["hash"]["positionSeconds"], 40)

    def test_completion_and_delete_keep_permanent_state(self):
        store = Store(self.path)
        for source, complete in (("watched_complete", True), ("library_delete", False)):
            store.record({"tmdbId": 7, "source": source, "completed": complete})
        self.assertEqual(store.history()["watchedTmdbIds"], [7])
        self.assertEqual(len(store.history()["entries"]), 2)

    def test_completion_enrichment_respects_manual_watch_event_order(self):
        store = Store(self.path)
        unwatched = {"source": "manual_watched", "tmdbId": 7, "watched": False}
        completion = {"source": "watched_complete", "title": "Example", "completed": True}
        store.record(unwatched)
        store.enrich_event(store.record_event(completion), {"tmdbId": 7})
        self.assertIn(("movie", "7"), store.history()["watched"])
        pending = store.record_event(completion)
        store.record(unwatched)
        store.enrich_event(pending, {"tmdbId": 7})
        self.assertEqual(store.history()["watchedTmdbIds"], [])
        self.assertNotIn(("movie", "7"), store.history()["watched"])

    def test_concurrent_import_is_deduplicated(self):
        store = Store(self.path)
        data = "Title,Date\nExample,12/18/25\n"
        with ThreadPoolExecutor(max_workers=4) as pool:
            runs = list(pool.map(lambda _: import_history(store, "netflix", data), range(8)))
        self.assertEqual(sum(run["imported"] for run in runs), 1)
        self.assertEqual(len(store.import_runs()), 8)


class ImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = Store(Path(temp.name) / "cinera.db")

    def verify_import(self, source, payload, count, resolver=None):
        first = import_history(self.store, source, payload, resolver)
        second = import_history(self.store, source, payload, resolver)
        self.assertEqual((first["imported"], second["imported"], second["skipped"]), (count, 0, count))
        self.assertEqual(len(self.store.import_runs()), 2)
        return self.store.history()["entries"]

    def test_netflix_show_normalization_and_dates(self):
        payload = ('\ufeffTitle,Date\n"Example: Season 1: Episode 2",2/3/25\n'
                   '"Example: Season 1: Episode 3",2/3/25\n"Example, The Movie",12/31/2025\n')
        first = import_history(self.store, "netflix", payload)
        self.assertEqual((first["imported"], first["skipped"]), (2, 1))
        self.assertEqual(import_history(self.store, "netflix", payload)["imported"], 0)
        show, movie = self.store.history()["entries"]
        self.assertEqual((show["title"], show["mediaType"], show["ts"]),
                         ("Example", "tv", "2025-02-03T00:00:00+00:00"))
        self.assertEqual((movie["title"], movie["mediaType"]), ("Example, The Movie", "movie"))

    def test_letterboxd_diary_and_ratings_with_resolver(self):
        payload = ("Date,Name,Year,Letterboxd URI,Rating,Watched Date\n"
                   "2025-01-01,Example,2022,,4.5,2024-12-30\n")
        def resolver(kind, title, year):
            self.assertEqual((kind, title, year), ("movie", "Example", 2022))
            return {"tmdbId": 301}
        event, = self.verify_import("letterboxd", payload, 1, resolver)
        self.assertEqual((event["tmdbId"], event["rating"], event["ts"]),
                         (301, 9, "2024-12-30T00:00:00+00:00"))
        self.assertEqual(self.store.history()["watchedTmdbIds"], [301])

    def test_letterboxd_watched_csv_when_rating_missing(self):
        event, = self.verify_import(
            "letterboxd", "Date,Name,Year,Letterboxd URI\n2024-12-30,Example,2022,\n", 1
        )
        self.assertIsNone(event["rating"])
        self.assertTrue(event["completed"])

    def test_trakt_movie_and_show_arrays(self):
        payload = {"movies": [{"movie": {"title": "Movie", "year": 2010, "ids": {"tmdb": 111}},
                               "last_watched_at": "2024-12-30T09:00:00-05:00", "rating": 8}],
                   "shows": [{"show": {"title": "TV", "ids": {"tmdb": 222}},
                              "last_watched_at": "2025-01-01T00:00:00Z"}]}
        movie, show = self.verify_import("trakt", json.dumps(payload), 2)
        self.assertEqual((movie["ts"], movie["rating"]), ("2024-12-30T14:00:00+00:00", 8))
        self.assertEqual((show["tmdbId"], show["mediaType"]), (222, "tv"))

    def test_trakt_ratings_only_do_not_count_as_watches(self):
        rows = [
            {"rating": 9, "rated_at": "2025-01-01T00:00:00Z", "plays": "0"},
            {"rating": 7},
            {"rated_at": "2025-01-02T00:00:00Z", "plays": -1},
            {"rating": 9, "watched_at": "2025-01-03T00:00:00Z"},
            {"rating": 8, "plays": "2"},
        ]
        for media_id, row in enumerate(rows, 1):
            row["movie"] = {"title": f"Movie {media_id}", "ids": {"tmdb": media_id}}
        run = import_history(self.store, "trakt", rows)
        self.assertEqual(run["imported"], 5)
        result = self.store.history()
        self.assertEqual([item["completed"] for item in result["entries"]],
                         [False, False, False, True, True])
        self.assertEqual(result["watchedTmdbIds"], [4, 5])
        self.assertEqual(result["entries"][0]["rating"], 9)

    def test_reimport_enriches_offline_row_in_place(self):
        csv = "Title,Date\nExample,1/1/26\n"
        self.assertEqual(import_history(self.store, "netflix", csv)["imported"], 1)
        self.assertIsNone(self.store.history()["entries"][0].get("tmdbId"))

        def resolve(kind, title, year):
            return {"tmdbId": 31, "year": 2020}

        enriched = import_history(self.store, "netflix", csv, resolve)
        self.assertEqual((enriched["imported"], enriched["skipped"]), (1, 0))
        history = self.store.history()
        self.assertEqual(len(history["entries"]), 1)
        self.assertEqual(history["entries"][0]["tmdbId"], 31)
        self.assertEqual(history["watchedTmdbIds"], [31])
        self.assertIn(("movie", "31"), history["watched"])
        self.assertNotIn(("movie", "example"), history["watched"])
        rerun = import_history(self.store, "netflix", csv, resolve)
        self.assertEqual((rerun["imported"], rerun["skipped"]), (0, 1))

    def test_netflix_reimport_changes_kind_and_title_without_changing_dedupe(self):
        csv = "Title,Date\nOne Piece: East Blue,1/1/26\nOne Piece: East Blue,1/2/26\n"
        import_history(self.store, "netflix", csv)
        def resolve(kind, title, year):
            return {"tmdbId": 42, "mediaType": "tv", "title": "ONE PIECE", "year": "1999"}
        with patch("cinera_server.tmdb.TMDB.resolve_for_import", side_effect=resolve) as match:
            result = import_history(self.store, "netflix", csv, match)
        match.assert_called_once_with("movie", "One Piece: East Blue", None)
        self.assertEqual((result["imported"], result["skipped"], result["matched"]), (2, 0, 2))
        history = self.store.history()
        self.assertEqual(history["watched"], {("tv", "42")})
        self.assertEqual([event["title"] for event in history["entries"]], ["ONE PIECE"] * 2)
        result = import_history(self.store, "netflix", csv, resolve)
        self.assertEqual((result["imported"], result["skipped"], result["matched"]), (0, 2, 0))

    def test_netflix_uses_full_numbered_movie_subtitle_for_resolution(self):
        csv = "Title,Date\nAdventure: Part 2,1/1/26\n"
        import_history(self.store, "netflix", csv)
        self.store.cache_put("tmdb:search/movie?query=Adventure%3A+Part+2",
                             {"results": [{"id": 44, "title": "Adventure: Part 2"}]})
        client = TMDB("", self.store)
        result = import_history(self.store, "netflix", csv,
                                lambda *args: client.resolve_for_import(*args, source="netflix"))
        self.assertEqual(result["matched"], 1)
        event, = self.store.history()["entries"]
        self.assertEqual((event["mediaType"], event["title"]), ("movie", "Adventure: Part 2"))

    def test_backfill_groups_title_and_year_and_preserves_title_only_unwatch(self):
        for year in (2020, 2020, 2021):
            self.store.record({"tmdbId": "unknown", "title": "Example", "mediaType": "movie",
                               "year": year, "completed": True})
        self.store.record({"source": "manual_watched", "watched": False,
                           "title": "example", "mediaType": "movie", "year": 2020})
        version = self.store.version
        calls = []
        def resolve(kind, title, year):
            calls.append((kind, title.casefold(), year))
            return {"tmdbId": year, "title": "EXAMPLE", "mediaType": "tv", "year": year}
        result = self.store.backfill_unlinked(resolve, limit=1)
        self.assertEqual(result, {"checked": 1, "enrichedEvents": 3, "matchedTitles": 1, "remaining": 1})
        self.assertEqual(calls, [("movie", "example", 2020)])
        self.assertGreater(self.store.version, version)
        history = self.store.history()
        self.assertEqual(history["explicitlyUnwatched"], {("tv", "2020")})
        self.assertEqual(history["watchedTmdbIds"], [])
        self.assertEqual(history["watched"], {("movie", "title:example:2021")})
        self.assertEqual(self.store.backfill_unlinked(resolve)["remaining"], 0)
        self.assertEqual(self.store.history()["watchedTmdbIds"], [2021])

    def test_simkl_wrapped_items_and_user_ratings(self):
        payload = {"data": {"movies": [{"title": "Movie", "ids": {"tmdb": "10"},
                                        "status": "completed", "user_rating": 9}],
                            "shows": [{"show": {"title": "Show", "ids": {"tmdb": 20}},
                                       "last_watched_at": "2025-02-20T00:00:00Z"},
                                      {"title": "Later", "status": "plantowatch"}]}}
        movie, show = self.verify_import("simkl", payload, 2)
        self.assertEqual((movie["tmdbId"], movie["rating"], show["tmdbId"]), (10, 9, 20))

    def test_backfill_does_not_override_manual_unwatch(self):
        self.store.record({"source": "manual_watched", "tmdbId": 43, "watched": False})
        import_history(self.store, "trakt", [{"title": "Example", "ids": {"tmdb": 43}}])
        self.assertEqual(self.store.history()["watchedTmdbIds"], [])
        self.assertNotIn(("movie", "43"), self.store.history()["watched"])

    def test_trakt_ratings_group_without_watch_metadata_not_watched(self):
        payload = {"ratings": [{"movie": {"title": "Unseen", "ids": {"tmdb": 77}}}]}
        run = import_history(self.store, "trakt", payload)
        self.assertEqual(run["imported"], 1)
        history = self.store.history()
        self.assertFalse(history["entries"][0]["completed"])
        self.assertEqual(history["watchedTmdbIds"], [])

    def test_tmdb_offline_does_not_prevent_import_or_cache_use(self):
        with patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=OSError) as request:
            client = TMDB("", self.store)
            self.assertIsNone(client.resolve("movie", "Example", None))
            request.assert_not_called()
            self.store.cache_put("tmdb:search/movie?query=Example", {
                "results": [{"id": 31, "title": "Example", "release_date": "2020-01-01"}]
            })
            self.assertEqual(client.resolve("movie", "Example", None)["tmdbId"], 31)
            self.assertEqual(import_history(self.store, "netflix", "Title,Date\nUnknown,1/1/26\n",
                                            client.resolve)["imported"], 1)
            request.assert_not_called()

    def test_tmdb_seerr_fallback_normalizes_camelcase_items(self):
        class FakeResp:
            def __init__(self, payload):
                self._payload = payload
            def read(self):
                return json.dumps(self._payload).encode()
            def __enter__(self):
                return self
            def __exit__(self, *args):
                return False

        def fake_open(req, timeout=4):
            self.assertEqual(req.get_header("X-api-key"), "seerr-test-key")
            if "/genres/movie" in req.full_url:
                return FakeResp([{"id": 878, "name": "Sci-Fi"}])
            return FakeResp({"results": [
                {"id": 99, "title": "Arrival", "releaseDate": "2016-11-11",
                 "genreIds": [878], "posterPath": "/arr.jpg", "backdropPath": "/bg.jpg", "voteAverage": 7.9}
            ]})

        with patch("cinera_server.tmdb.urllib.request.urlopen", side_effect=fake_open):
            client = TMDB("", self.store, seerr_url="http://seerr.local:5055", seerr_api_key="seerr-test-key")
            recs = client.related("movie", 42)
            self.assertEqual(len(recs), 1)
            self.assertEqual(recs[0]["tmdbId"], 99)
            self.assertEqual(recs[0]["genres"], ["Sci-Fi"])
            self.assertEqual(recs[0]["posterPath"], "/arr.jpg")
            self.assertEqual(recs[0]["voteAverage"], 7.9)
