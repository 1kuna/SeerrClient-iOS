import json
import secrets
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server import playnow
from cinera_server.db import Store
from cinera_server.integrations import Services
from cinera_server.server import CineraServer


class LocalServices(Services):
    def __init__(self):
        super().__init__()
        self.calls = []
        self.resume = {"PlaybackPositionTicks": 123, "Played": False}
        self.supports_user_data = True

    def jellyfin(self, path, token, **options):
        self.calls.append(("jellyfin", path, options))
        if path == "/Users/Me":
            return {"Id": "local-user", "Name": "Local viewer", "Policy": {}}
        if path == "/Users/local-user/Items/local-film/UserData":
            if self.supports_user_data:
                self.resume.update(options["payload"])
                return self.resume
            raise urllib.error.HTTPError("", 404, "Missing", None, None)
        if path == "/UserItems/local-film/UserData?userId=local-user":
            raise urllib.error.HTTPError("", 404, "Missing", None, None)
        if path == "/Users/local-user/PlayedItems/local-film":
            if options["method"] == "POST":
                self.resume.update(PlaybackPositionTicks=0, Played=True)
            else:
                self.resume["Played"] = False
            return self.resume
        if "/Items?" in path:
            return {"Items": [{"Id": "local-film", "Name": "Example", "Type": "Movie",
                               "ProviderIds": {"Tmdb": "121"}, "Genres": ["Drama"],
                               "ProductionYear": 2020, "UserData": dict(self.resume)}]}
        if path.endswith("/Items/local-film"):
            return {"Type": "Movie", "ProviderIds": {"Tmdb": "121"}, "Genres": ["Drama"]}
        return None

    def arr(self, kind, path, **options):
        self.calls.append((kind, path, options))
        if path == "movie":
            return [{"id": 9, "tmdbId": 121, "title": "Example", "hasFile": True}]
        if path == "series":
            return [{"id": 7, "tmdbId": 15, "tvdbId": 16}]
        if path == "episode?seriesId=7":
            return [{"id": 32, "seasonNumber": "1", "episodeNumber": "2"},
                    {"id": 33, "seasonNumber": "1", "episodeNumber": "20"},
                    {"id": 34, "seasonNumber": None}]
        if path.startswith("release?"):
            return [
                {"title": "Example.2020.2160p.HDTS.x265", "seeders": 1000,
                 "guid": "junk", "indexerId": 1, "size": 10_000_000_000},
                {"title": "Example.2020.2160p.AMZN.WEB-DL.HDR-NTb", "seeders": 80,
                 "guid": "first", "indexerId": 1, "size": 10_000_000_000},
                {"title": "Example.2020.2160p.NF.WEB-DL.HDR-FLUX", "seeders": 30,
                 "guid": "second", "indexerId": 1, "size": 11_000_000_000},
            ]
        if path == "release" and options["payload"]["guid"] == "first":
            raise urllib.error.HTTPError("", 422, "Rejected", None, None)
        return None


class HTTPTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=".")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.store = Store(self.root / "cinera.db")
        environment = patch.dict("os.environ", {
            name: "" for name in (
                "BAZARR_URL", "BAZARR_API_KEY", "SEERR_URL", "SEERR_API_KEY", "TMDB_API_KEY"
            )
        })
        environment.start()
        self.addCleanup(environment.stop)
        self.services = LocalServices()
        self.token = secrets.token_urlsafe()
        self.server = CineraServer(("127.0.0.1", 0), self.store, services=self.services,
                                   token_validator=lambda value: value == self.token)
        self.addCleanup(self.server.server_close)
        worker = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.01},
                                  daemon=True)
        worker.start()
        self.addCleanup(worker.join, 2)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_port}"
        qbit = patch.object(playnow, "QBIT_URL", "")
        qbit.start()
        self.addCleanup(qbit.stop)

    def call(self, path, body=None, *, auth=True, headers=None, expected=200, method=None):
        headers = dict(headers or {})
        if auth:
            headers["Authorization"] = f"Bearer {self.token}"
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
            headers.setdefault("Content-Type", "application/json")
        request = urllib.request.Request(self.base + path, data=body, headers=headers, method=method)
        try:
            response = urllib.request.urlopen(request, timeout=3)
        except urllib.error.HTTPError as exc:
            response = exc
        with response:
            self.assertEqual(response.status, expected, (path, response.status))
            raw = response.read()
            if response.headers.get_content_type() == "application/json":
                return json.loads(raw)
            return raw

    def test_remove_continue_watching_preserves_watched_history_and_files(self):
        movie = self.root / "Example.mkv"
        movie.write_bytes(b"fixture media")
        self.call("/api/history/watched", {
            "itemId": "local-film", "tmdbId": 121, "title": "Example",
        })
        self.call("/api/playnow/progress", {
            "hash": "saved-hash", "tmdbId": "121", "title": "Example", "positionSeconds": 120,
        })
        before = self.call("/api/history")
        self.services.resume = {"PlaybackPositionTicks": 123, "Played": False}
        self.services.calls.clear()
        body = {"itemId": "local-film", "tmdbId": 121}
        path = "/api/continue-watching/remove"
        self.call(path, body, auth=False, expected=401)
        self.call(path, {"itemId": "../local-film"}, expected=400)
        self.assertEqual(self.services.resume["PlaybackPositionTicks"], 123)
        self.assertIn("saved-hash", self.store.progress())
        self.assertEqual(self.call(path, body), {"ok": True})
        self.assertEqual(self.call(path, body), {"ok": True})
        self.assertEqual(self.services.resume, {"PlaybackPositionTicks": 0, "Played": False})
        self.assertEqual(self.store.progress(), {})
        self.assertEqual(movie.read_bytes(), b"fixture media")
        self.assertEqual(self.services.calls, [(
            "jellyfin", "/Users/local-user/Items/local-film/UserData",
            {"method": "POST", "payload": {"PlaybackPositionTicks": 0, "Played": False}, "timeout": 5},
        )] * 2)
        self.assertEqual(self.call("/api/history"), before)

    def test_remove_continue_watching_uses_legacy_played_state_when_needed(self):
        self.services.supports_user_data = False
        self.assertEqual(self.call("/api/continue-watching/remove", {"itemId": "local-film"}), {"ok": True})
        self.assertEqual(self.services.resume, {"PlaybackPositionTicks": 0, "Played": False})
        self.assertEqual([(path, opts.get("method")) for _, path, opts in self.services.calls], [
            ("/Users/Me", None),
            ("/Users/local-user/Items/local-film/UserData", "POST"),
            ("/UserItems/local-film/UserData?userId=local-user", "POST"),
            ("/Users/local-user/PlayedItems/local-film", "POST"),
            ("/Users/local-user/PlayedItems/local-film", "DELETE"),
        ])

    def test_remove_download_resume_does_not_contact_the_media_server(self):
        self.call("/api/playnow/progress", {"hash": "abcdef", "positionSeconds": 30})
        self.assertEqual(self.call("/api/continue-watching/remove", {
            "itemId": "playnow", "hash": "ABCDEF",
        }), {"ok": True})
        self.assertEqual(self.store.progress(), {})
        self.assertEqual(self.services.calls, [])

    def test_health_auth_options_and_info(self):
        self.assertTrue(self.call("/health", auth=False)["ok"])
        self.assertEqual(self.call("/api/server/info", auth=False, expected=401)["error"], "unauthorized")
        self.assertEqual(self.call("/api/server/info")["name"], "Cinera Server")
        self.assertEqual(self.call("/api/history", auth=False, method="OPTIONS", expected=204), b"")
        self.assertIn("entries", self.call("/api/history", auth=False,
                                          headers={"Authorization": f'MediaBrowser Token="{self.token}"'}))
        query = urllib.parse.urlencode({"ApiKey": self.token})
        self.assertEqual(self.call("/api/status?" + query, auth=False)["completedTmdbIds"], ["movie-121"])

    def test_handoff_takeover(self):
        self.call("/api/handoff/takeover", {"deviceId": "other"}, expected=404)
        heartbeat = {"deviceId": "client", "title": "Example", "itemId": "local-film",
                     "positionSeconds": 79, "durationSeconds": 100, "isPlaying": False}
        self.assertFalse(self.call("/api/handoff/heartbeat", heartbeat)["shouldPause"])
        current = self.call("/api/handoff/current")["active"]
        self.assertEqual((current["deviceId"], current["positionSeconds"]), ("client", 79))
        handoff = {"deviceId": "other", "deviceName": "TV", "reuseStream": True}
        self.assertEqual(self.call("/api/handoff/takeover", handoff)["session"]["deviceId"], "client")
        pause = self.call("/api/handoff/heartbeat", heartbeat)
        self.assertEqual((pause["shouldPause"], pause["preserveEncoding"], pause["handedOffTo"]),
                         (True, True, "TV"))
        self.call("/api/handoff/clear", {"deviceId": "other"})
        self.assertIsNone(self.call("/api/handoff/current")["active"])

    def test_handoff_is_isolated_by_jellyfin_user_and_strips_stream_credentials(self):
        tokens = {"a": "user-1", "b": "user-2", "a-second-device": "user-1"}
        self.server.token_validator = lambda token: {"id": tokens[token]} if token in tokens else None

        def handoff(path, token, body=None, expected=200):
            return self.call(f"/api/handoff/{path}", body, auth=False, expected=expected,
                             headers={"Authorization": f"Bearer {token}"})

        url = "https://media/stream?ApiKey=secret&profile=HD%20TV&api_key=old&%74oken=key&profile=SD#part"
        handoff("heartbeat", "a", {"deviceId": "shared-device-id", "streamURL": url})
        clean = "https://media/stream?profile=HD%20TV&profile=SD#part"
        self.assertEqual(handoff("current", "a-second-device")["active"]["streamURL"], clean)
        self.assertIsNone(handoff("current", "b")["active"])
        handoff("takeover", "b", {"deviceId": "other"}, expected=404)
        handoff("clear", "b", {"deviceId": "shared-device-id"})
        taken = handoff("takeover", "a-second-device", {"deviceId": "other"})
        self.assertEqual(taken["session"]["streamURL"], clean)
        self.assertFalse(handoff("heartbeat", "b", {"deviceId": "shared-device-id"})["shouldPause"])
        self.assertTrue(handoff("heartbeat", "a", {"deviceId": "shared-device-id"})["shouldPause"])
        self.assertEqual(handoff("current", "a")["active"]["deviceId"], "other")
        self.assertNotIn("pauseSeq", self.server.handoff.sessions["user-1"])

    def test_completion_heartbeat_returns_while_metadata_is_blocked(self):
        lookup_started = threading.Event()
        release_lookup = threading.Event()
        enrichment_done = threading.Event()
        enrich = self.store.enrich_event

        def get_details(token, item_id):
            lookup_started.set()
            if not release_lookup.wait(5):
                return {}
            return {"tmdbId": "121", "mediaType": "movie"}

        def enrich_event(*args):
            try:
                enrich(*args)
            finally:
                enrichment_done.set()

        heartbeat = {"deviceId": "client", "title": "Example", "itemId": "local-film",
                     "positionSeconds": 85, "durationSeconds": 100}
        with patch.object(self.services, "completion_details", side_effect=get_details) as lookup:
            with patch.object(self.store, "enrich_event", side_effect=enrich_event):
                try:
                    self.assertTrue(self.call("/api/handoff/heartbeat", heartbeat)["ok"])
                    self.assertTrue(lookup_started.wait(2))
                    history = self.call("/api/history")
                    self.assertEqual(len(history["entries"]), 1)
                    self.assertTrue(history["entries"][0]["completed"])
                    self.assertEqual(history["watchedTmdbIds"], [])
                    self.call("/api/handoff/heartbeat", heartbeat)
                    lookup.assert_called_once_with(self.token, "local-film")
                finally:
                    release_lookup.set()
                    self.assertTrue(enrichment_done.wait(2))
        history = self.call("/api/history")
        self.assertEqual(len(history["entries"]), 1)
        self.assertEqual(history["watchedTmdbIds"], [121])

    def test_delete_requires_jellyfin_delete_permission(self):
        self.server.token_validator = self.services.validate_token
        payload = {"tmdbId": 121, "title": "Example"}
        self.assertEqual(self.call("/api/library/delete", payload, expected=403)["error"], "forbidden")
        self.assertEqual(self.services.validate_token(self.token),
                         {"id": "local-user", "name": "Local viewer", "isAdmin": False, "canDelete": False})
        self.assertEqual([call[1] for call in self.services.calls], ["/Users/Me"])
        for policy in ({"IsAdministrator": True}, {"EnableContentDeletion": True}):
            with self.subTest(policy=policy), patch.object(
                self.services, "user", return_value={"Id": "local-user", "Policy": policy}
            ):
                self.assertTrue(self.call("/api/library/delete", payload)["deleted"]["arr"])
        self.server.token_validator = lambda token: {"isAdmin": False, "canDelete": False}
        self.call("/api/library/delete", payload, expected=403)
        self.server.token_validator = lambda token: {"id": "test-user"}
        self.assertTrue(self.call("/api/library/delete", payload)["deleted"]["arr"])

    def test_movie_torrent_deletion_matches_year_from_arr_or_jellyfin(self):
        torrents = [
            {"hash": "original", "name": "Example.1990.1080p.WEB-DL"},
            {"hash": "original-bracketed", "name": "Example.[1990].1080p.WEB-DL"},
            {"hash": "original-suffix", "name": "Example.1080p.WEB-DL.1990"},
            {"hash": "remake", "name": "Example.2020.1080p.WEB-DL"},
            {"hash": "yearless", "name": "Example.1080p.WEB-DL"},
        ]
        for source in ("arr", "jellyfin", None):
            result = {"id": 9, "tmdbId": 121, "title": "Example"}
            match = {"Id": "local-film", "Name": "Example", "ProductionYear": 2020}
            if source == "arr":
                result["year"] = 2020
            with (
                self.subTest(source=source),
                patch.object(self.services, "arr", side_effect=[[result], None]),
                patch.object(self.services, "jellyfin_match", return_value=match if source == "jellyfin" else None),
                patch.object(playnow, "QBIT_URL", "fixture"),
                patch.object(playnow, "qbit_get", return_value=torrents),
                patch.object(playnow, "qbit_post", return_value=True) as delete_torrents,
            ):
                hashes = "remake|yearless" if source else "yearless"
                deleted = self.call("/api/library/delete", {"title": "Example", "tmdbId": 121})["deleted"]
                self.assertEqual(deleted["qbit"], len(hashes.split("|")))
                delete_torrents.assert_called_once_with("/api/v2/torrents/delete",
                                                        {"hashes": hashes, "deleteFiles": "true"})

    def test_tv_torrent_deletion_matches_episodes_and_season_packs(self):
        names = ["Example.S02E05.1080p.WEB-DL", "Example_S02_1080p", "Example.Season.2.720p",
                 "Example.2020.2x05.1080p", "Example.2001.S01E01.1080p", "Example.Other.Show.S02E05.1080p"]
        torrents = [{"name": name, "hash": str(index)} for index, name in enumerate(names)]
        with (
            patch.object(self.services, "arr", side_effect=[[{"id": 9, "tmdbId": 15, "year": 2020}], None]),
            patch.object(playnow, "QBIT_URL", "fixture"),
            patch.object(playnow, "qbit_get", return_value=torrents),
            patch.object(playnow, "qbit_post", return_value=True) as delete_torrents,
        ):
            result = self.call("/api/library/delete", {"title": "Example", "tmdbId": 15, "mediaType": "tv"})
        self.assertEqual(result["deleted"]["qbit"], 4)
        delete_torrents.assert_called_once_with("/api/v2/torrents/delete",
                                                {"hashes": "0|1|2|3", "deleteFiles": "true"})

    def test_rating_round_trip_preserves_manual_unwatch_and_survives_restart(self):
        data = {"tmdbId": 121, "mediaType": "movie", "title": "Example"}
        self.call("/api/history/watched", {**data, "watched": False})
        for tier in ("dislike", "like", "love", None, "dislike", "none"):
            with self.subTest(tier=tier):
                expected = None if tier == "none" else tier
                response = self.call("/api/history/rating", {**data, "tier": tier})
                self.assertEqual(response["tier"], expected)
                history = self.call("/api/history")
                self.assertEqual(history["ratings"], {"movie-121": tier} if expected else {})
                self.assertEqual(history["ratingsByTmdbId"], {"121": tier} if expected else {})
                self.assertEqual(history["watchedTmdbIds"], [])
                self.assertEqual(history["entries"][-1]["source"], "manual_rating")
                self.assertEqual(history["entries"][-1]["tier"], expected)
        self.call("/api/history/rating", {**data, "tier": "love", "markWatched": True})
        self.call("/api/history/rating", {**data, "tier": "like"})
        self.server.store = Store(self.root / "cinera.db")
        history = self.call("/api/history")
        self.assertEqual(history["watchedTmdbIds"], [121])
        self.assertEqual(history["ratings"], {"movie-121": "like"})
        self.call("/api/history/rating", {**data, "mediaType": "tv", "tier": "love"})
        history = self.call("/api/history")
        self.assertEqual(history["ratings"], {"movie-121": "like", "tv-121": "love"})
        self.assertEqual(history["ratingsByTmdbId"], {"121": "love"})

    def test_rating_rejects_invalid_and_unauthenticated_updates(self):
        data = {"tmdbId": 121, "mediaType": "movie", "tier": "like"}
        self.call("/api/history/rating", data, auth=False, expected=401)
        for invalid in ({"tier": "bad"}, {"tier": []}, {"mediaType": "show"}, {"tmdbId": -5},
                        {"markWatched": "false"}):
            self.call("/api/history/rating", {**data, **invalid}, expected=400)
        self.call("/api/history/rating", {"tmdbId": 121, "mediaType": "movie"}, expected=400)
        self.assertEqual(self.call("/api/history")["entries"], [])

    def test_backfill_http_updates_rows_and_respects_manual_unwatch(self):
        data = b"Title,Date\nOne Piece: East Blue,1/1/26\nOne Piece: East Blue,1/2/26\nUnknown,1/3/26\n"
        kwargs = {"headers": {"Content-Type": "text/csv"}}
        response = self.call("/api/import/netflix", data, **kwargs)
        self.assertEqual((response["imported"], response["matched"]), (3, 0))
        self.call("/api/history/backfill-tmdb", {}, auth=False, expected=401)
        for invalid in (0, True, 1.5, "50"):
            self.call("/api/history/backfill-tmdb", {"limit": invalid}, expected=400)
        self.store.record({"source": "manual_watched", "tmdbId": 42, "mediaType": "tv", "watched": False})
        self.store.cache_put("tmdb:search/tv?query=One+Piece", {"results": [
            {"id": 42, "name": "ONE PIECE", "first_air_date": "1999-01-01", "vote_count": 850}
        ]})

        result = self.call("/api/history/backfill-tmdb", {"limit": 1500})
        self.assertEqual(result, {"ok": True, "checked": 2, "enrichedEvents": 2,
                                  "matchedTitles": 1, "remaining": 1})
        history = self.call("/api/history")
        self.assertEqual(len(history["entries"]), 4)
        for event in history["entries"][:2]:
            self.assertEqual((event["title"], event["mediaType"], event["tmdbId"], event["year"]),
                             ("ONE PIECE", "tv", 42, "1999"))
        self.assertNotIn(42, history["watchedTmdbIds"])
        self.assertEqual(self.store.history()["explicitlyUnwatched"], {("tv", "42")})
        self.assertNotIn(("movie", "title:one piece: east blue:"), self.store.history()["watched"])
        response = self.call("/api/import/netflix", data, **kwargs)
        self.assertEqual((response["imported"], response["skipped"]), (0, 3))

    def test_recommendations_http_excludes_disliked_titles_and_anchors(self):
        liked = {"tmdbId": 500, "mediaType": "movie", "title": "Favorite"}
        disliked = {**liked, "tmdbId": 501, "title": "Disliked"}
        candidate = {**liked, "tmdbId": 502, "title": "Related", "voteCount": 100}
        self.call("/api/history/rating", {**liked, "tier": "love"})
        self.call("/api/history/rating", {**disliked, "tier": "dislike"})

        with (
            patch.object(self.server.fetcher, "related", return_value=[disliked, candidate]) as related,
            patch.object(self.server.fetcher, "trending", return_value=[]),
        ):
            shelves = self.call("/api/recommendations")["shelves"]
            self.assertCountEqual([call.args for call in related.call_args_list],
                                  [("movie", 500), ("movie", 501)])
        self.assertEqual([shelf["title"] for shelf in shelves],
                         ["Top Picks For You", "Because You Loved Favorite"])
        for shelf in shelves:
            self.assertEqual([(item["tmdbId"], item["reason"]) for item in shelf["items"]],
                             [(502, "Because you loved Favorite")])

    def test_heartbeat_records_partial_playback_for_recommendations(self):
        enriched = threading.Event()
        enrich = self.store.enrich_event

        def finish(*args):
            try:
                enrich(*args)
            finally:
                enriched.set()

        with patch.object(self.store, "enrich_event", side_effect=finish):
            data = {"deviceId": "client", "title": "Example", "itemId": "local-film",
                    "positionSeconds": 35, "durationSeconds": 100}
            self.call("/api/handoff/heartbeat", data)
            self.assertTrue(enriched.wait(2))
            self.call("/api/handoff/heartbeat", data)
        history = self.call("/api/history")
        self.assertEqual(history["watchedTmdbIds"], [])
        self.assertEqual(len(history["entries"]), 1)
        event = history["entries"][0]
        self.assertEqual((event["source"], event["tmdbId"], event["watchedPercent"]),
                         ("watch_progress", "121", 35.0))

    def test_watchlist_removal_follows_manual_watched_and_rating_flags(self):
        movie = {"tmdbId": 121, "mediaType": "movie", "title": "Example"}
        series = {"tmdbId": 15, "mediaType": "tv", "title": "Series", "tier": "like"}
        with patch.object(self.services, "remove_from_watchlist") as remove:
            self.call("/api/history/watched", {**movie, "watched": False})
            self.call("/api/history/rating", {**series, "markWatched": False})
            self.call("/api/history/watched", {**movie, "tmdbId": "invalid", "watched": True})
            remove.assert_not_called()
            self.call("/api/history/watched", {**movie, "watched": True})
            self.call("/api/history/rating", {**series, "markWatched": True})
        self.assertEqual([call.args for call in remove.call_args_list], [("121", "movie"), ("15", "tv")])

    def test_history_merges_played_jellyfin_media_and_respects_manual_unwatch(self):
        played_items = [
            {"Type": "Movie", "ProviderIds": {"Tmdb": "121"}, "UserData": {"Played": True}},
            {"Type": "Series", "ProviderIds": {"Tmdb": "15"}, "UserData": {"Played": True}},
            {"Type": "Series", "ProviderIds": {"Tmdb": "16"}, "UserData": {"Played": False}},
        ]
        with patch.object(self.services, "jellyfin_items", return_value=played_items):
            self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [15, 121])
            self.call("/api/history/watched", {"tmdbId": 121, "watched": False})
            self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [15])
        with patch.object(self.services, "jellyfin_items", side_effect=OSError):
            self.call("/api/history/watched", {"tmdbId": 99, "watched": True, "itemId": "local-film"})
            self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [99])

    def test_handoff_completion_syncs_jellyfin_and_removes_movie_and_series_from_watchlist(self):
        def metadata(_token, item_id):
            return {"mediaType": "tv", "tmdbId": "15"} if item_id == "episode" else {"mediaType": "movie"}

        with (
            patch.object(self.services, "completion_details", side_effect=metadata),
            patch.object(self.services, "sync_watched") as sync,
            patch.object(self.services, "remove_from_watchlist") as remove,
        ):
            for item, kind, media_id in [("local-film", "movie", "121"), ("episode", "tv", "15")]:
                beat = {"itemId": item, "durationSeconds": 100, "playSessionId": "first",
                        "mediaType": kind, "completionOnly": True}
                if kind == "movie":
                    beat["tmdbId"] = media_id
                self.call("/api/handoff/heartbeat", {**beat, "positionSeconds": 84.9})
                self.assertEqual(remove.call_count, 0 if kind == "movie" else 1)
                self.call("/api/handoff/heartbeat", {**beat, "positionSeconds": 85})
                self.call("/api/handoff/heartbeat", {**beat, "positionSeconds": 95})
                remove.assert_called_with(media_id, kind)
                self.assertEqual(sync.call_args.args[1:], (kind, media_id, item, True))
            self.assertEqual(remove.call_count, 2)
            self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [15, 121])
            self.call("/api/handoff/heartbeat", {**beat, "playSessionId": "rewatch", "positionSeconds": 95})
            self.assertEqual(remove.call_count, 3)
            self.assertIsNone(self.call("/api/handoff/current")["active"])

    def test_playnow_completion_records_once_per_session_and_removes_from_watchlist(self):
        completed = threading.Event()
        progress = {"hash": "sample", "tmdbId": 15, "mediaType": "tv", "title": "Series",
                    "durationSeconds": 100, "sessionId": "first"}
        with patch.object(self.services, "remove_from_watchlist", side_effect=lambda *_: completed.set()) as remove:
            self.call("/api/playnow/progress", {**progress, "positionSeconds": 84.9})
            remove.assert_not_called()
            self.call("/api/playnow/progress", {**progress, "positionSeconds": 85})
            self.assertTrue(completed.wait(2))
            self.call("/api/playnow/progress", {**progress, "positionSeconds": 99})
            remove.assert_called_once_with("15", "tv")
            history = self.call("/api/history")
            self.assertEqual(history["watchedTmdbIds"], [15])
            self.assertEqual([entry["source"] for entry in history["entries"]], ["watched_complete"])
            completed.clear()
            self.call("/api/playnow/progress", {**progress, "sessionId": "rewatch", "positionSeconds": 90})
            self.assertTrue(completed.wait(2))
            self.assertEqual(remove.call_count, 2)

    def test_import_removes_completed_watchlist_matches_from_all_pages_and_ignores_404(self):
        watched = [{"type": "movie", "watched_at": "2025-12-27", "ids": {"tmdb": 121}},
                   {"type": "show", "watched_at": "2025-12-28", "ids": {"tmdb": 15}}]
        payload = {"history": watched, "ratings": [{"type": "movie", "ids": {"tmdb": 44}, "rating": 8}]}
        requested = []
        finished = threading.Event()

        def seerr(url, **options):
            requested.append((url, options))
            if url.endswith("page=1"):
                return {"results": [{"tmdbId": 121, "mediaType": "tv"}, {"tmdbId": 44, "mediaType": "movie"}],
                        "totalPages": 2}
            if url.endswith("page=2"):
                return {"results": [{"tmdbId": 15, "mediaType": "tv"}, {"tmdbId": 121, "mediaType": "movie"}],
                        "totalPages": 2}
            if len(requested) == 4:
                finished.set()
            raise urllib.error.HTTPError(url, 404, "Missing", None, None)

        with (
            patch.dict("os.environ", {"SEERR_URL": "https://seerr.invalid", "SEERR_API_KEY": "test"}),
            patch("cinera_server.integrations.request_json", side_effect=seerr),
        ):
            self.assertEqual(self.call("/api/import/trakt", payload)["imported"], 3)
            self.assertTrue(finished.wait(2))
            self.assertEqual(self.call("/api/import/trakt", payload)["imported"], 0)
        self.assertEqual({url.split("/watchlist/")[1] for url, _ in requested[2:]},
                         {"121?mediaType=movie", "15?mediaType=tv"})
        self.assertTrue(all(opts["headers"] == {"X-Api-Key": "test"} for _, opts in requested))
        self.assertTrue(all(opts["method"] == "DELETE" for _, opts in requested[2:]))

    def test_watchlist_mutations_skip_unconfigured_seerr_and_invalid_ids(self):
        with patch("cinera_server.integrations.request_json") as request:
            self.services.remove_imported_from_watchlist({("121", "movie")})
            self.services.remove_from_watchlist("121", "movie")
            with patch.dict("os.environ", {"SEERR_URL": "https://seerr.invalid", "SEERR_API_KEY": "test"}):
                self.services.remove_from_watchlist("not-numeric", "movie")
            request.assert_not_called()

    def test_history_progress_telemetry_and_delete(self):
        self.call("/api/history/watched", {"tmdbId": 121, "title": "Example", "itemId": "local-film"})
        self.call("/api/playnow/progress", {"hash": "sample", "title": "Example",
                                            "positionSeconds": 9, "durationSeconds": 110})
        status = self.call("/api/status")
        self.assertEqual(status["playNowProgress"]["sample"]["positionSeconds"], 9)
        self.call("/api/telemetry", {"type": "ready"})
        self.assertEqual(self.call("/api/telemetry")["events"][0]["type"], "ready")
        deleted = self.call("/api/library/delete", {"tmdbId": 121, "title": "Example"})
        self.assertTrue(deleted["deleted"]["arr"])
        history = self.call("/api/history")
        self.assertEqual(history["watchedTmdbIds"], [121])
        self.assertEqual([entry["source"] for entry in history["entries"]],
                         ["manual_watched", "library_delete"])
        self.call("/api/history/watched", {"tmdbId": 121, "watched": False})
        self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [])

    def test_legacy_episode_download_and_smart_release_fallback(self):
        result = self.call("/api/tv/download-episodes", {
            "tvdbId": 16, "episodes": [{"seasonNumber": "01", "episodeNumber": "02"}],
        })
        self.assertEqual(result["episodeCount"], 1)
        self.assertIn(("tv", "command", {"method": "POST",
                                       "payload": {"name": "EpisodeSearch", "episodeIds": [32]}}),
                      self.services.calls)
        result = self.call("/api/download/smart", {"tmdbId": 121})
        self.assertTrue(result["grabbed"])
        calls = [options["payload"]["guid"] for _, path, options in self.services.calls
                 if path == "release"]
        self.assertEqual(calls, ["first", "second"])
        scored = self.call("/api/releases/score", {
            "releases": [{"title": "Example.2020.2160p.HDCAM", "seeders": 100},
                         {"title": "Example.2020.1080p.WEB-DL", "seeders": 5}],
        })
        self.assertEqual([row["blocked"] for row in scored["releases"]], [False, True])

    def test_download_show_modes_start_only_the_first_missing_episode(self):
        episodes = [
            {"id": 25, "seasonNumber": 2, "episodeNumber": 1, "airDate": "2020-01-01"},
            {"id": 22, "seasonNumber": 1, "episodeNumber": 2, "airDateUtc": "2020-01-01T00:00:00Z"},
            {"id": 23, "seasonNumber": 1, "episodeNumber": 3, "airDate": "2999-01-01"},
            {"id": 26, "seasonNumber": 2, "episodeNumber": 2, "airDateUtc": "2999-01-01T00:00:00Z"},
            {"id": 24, "seasonNumber": 1, "episodeNumber": 4, "hasFile": True, "airDate": "2020-01-01"},
            {"id": 21, "seasonNumber": 1, "episodeNumber": 1, "airDate": "2020-01-01"},
            {"id": 20, "seasonNumber": 0, "episodeNumber": 1, "airDate": "2020-01-01"},
        ]
        original_arr = self.services.arr

        def arr(kind, path, **options):
            if path == "episode?seriesId=7":
                return episodes
            return original_arr(kind, path, **options)

        explicit = [{"seasonNumber": 2, "episodeNumber": 1}, {"seasonNumber": 1, "episodeNumber": 4},
                    {"seasonNumber": 1, "episodeNumber": 2}]
        cases = [
            ("/api/tv/download-show", {"mode": "all"}, ["S01E01", "S01E02", "S02E01"], 21),
            ("/api/tv/download-show", {"seasons": [1]}, ["S01E01", "S01E02"], 21),
            ("/api/tv/download-show", {"episodes": explicit}, ["S01E02", "S02E01"], 22),
            ("/api/tv/download-episodes", {"episodes": explicit}, ["S01E02", "S02E01"], 22),
        ]
        with patch.object(self.services, "arr", side_effect=arr):
            for path, selection, codes, first in cases:
                with self.subTest(path=path, selection=selection):
                    self.services.calls.clear()
                    body = {"tmdbId": "15", "title": "Snowfall", **selection}
                    result = self.call(path, body)
                    self.assertEqual(result["queuedCount"], len(codes))
                    self.assertEqual(result["startedEpisode"], codes[0])
                    self.assertEqual([ep["code"] for ep in result["episodes"]], codes)
                    self.assertEqual([ep["status"] for ep in result["episodes"]],
                                     ["searching"] + ["queued"] * (len(codes) - 1))
                    retry = self.call(path, body)
                    self.assertIsNone(retry["startedEpisode"])
                    commands = [options["payload"] for _, endpoint, options in self.services.calls
                                if endpoint in ("command", "episode/monitor")]
                    self.assertEqual(commands, [{"episodeIds": [first], "monitored": True},
                                                {"name": "EpisodeSearch", "episodeIds": [first]}])
                    self.store.clear_tv_queue(series_id=7)

    def test_download_show_adds_sonarr_series_without_bulk_search(self):
        def arr(kind, path, **options):
            if path == "series":
                if options.get("method") == "POST":
                    self.assertEqual(options["payload"], {
                        "title": "New Show", "tvdbId": 44, "titleSlug": "new-show", "images": [],
                        "qualityProfileId": 2, "seasons": [{"seasonNumber": 1, "monitored": False}],
                        "rootFolderPath": "/tv", "monitored": True, "seasonFolder": True,
                        "addOptions": {"monitor": "none", "searchForMissingEpisodes": False,
                                       "searchForCutoffUnmetEpisodes": False},
                    })
                    return {"id": 8, "title": "New Show"}
                return []
            if path == "series/lookup?term=tvdb%3A44":
                return [{"title": "New Show", "tvdbId": 44, "titleSlug": "new-show",
                         "seasons": [{"seasonNumber": 1, "monitored": True}]}]
            if path == "qualityprofile":
                return [{"id": 1, "name": "Any"}, {"id": 2, "name": "4K Compact"}]
            if path == "rootfolder":
                return [{"path": "/tv"}]
            if path == "episode?seriesId=8":
                return [{"id": 40, "seasonNumber": 1, "episodeNumber": 1}]
            return None

        with patch.object(self.services, "arr", side_effect=arr):
            result = self.call("/api/tv/download-show", {"tmdbId": 51, "tvdbId": 44, "mode": "all"})
        self.assertEqual((result["seriesId"], result["startedEpisode"]), (8, "S01E01"))

    def test_status_groups_episode_metrics_and_preserves_existing_items(self):
        self.store.enqueue_tv_episodes(7, 15, "Snowfall", "/snowfall.jpg", [
            {"id": 31, "seasonNumber": 1, "episodeNumber": 1, "title": "Pilot"},
            {"id": 32, "seasonNumber": 1, "episodeNumber": 2, "title": "Episode Two"},
            {"id": 33, "seasonNumber": 1, "episodeNumber": 3, "title": "Episode Three"},
        ])
        self.store.update_tv_episode_status(7, 1, 1, "completed")
        self.store.update_tv_episode_status(7, 1, 2, "downloading")
        h = "a" * 40
        torrent = {"name": "Snowfall.S01E02.1080p", "hash": h, "progress": 0.42, "dlspeed": 12400000,
                   "eta": 110, "readyToStart": True, "streamPath": f"/stream/{h}/index.m3u8"}
        other = {"name": "Snowfall Returns S01E03", "hash": "b" * 40, "progress": 0.9, "readyToStart": True}
        with patch.dict(playnow.torrent_statuses, {h: torrent, other["hash"]: other}, clear=True):
            status = self.call("/api/status")
        self.assertEqual(status["items"], [torrent, other])
        self.assertEqual(status["completedNames"], [])
        self.assertEqual(status["completedTmdbIds"], ["movie-121"])
        self.assertEqual(status["playNowProgress"], {})
        show, = status["tvQueues"]
        self.assertEqual((show["tmdbId"], show["posterPath"], show["currentEpisodeCode"]),
                         (15, "/snowfall.jpg", "S01E02"))
        self.assertEqual([show[f"{label}Episodes"] for label in
                          ("total", "completed", "downloading", "queued", "failed")], [3, 1, 1, 1, 0])
        self.assertAlmostEqual(show["overallProgress"], 1.42 / 3)
        self.assertEqual(show["playNowHash"], h)
        self.assertEqual(show["currentProgress"], 0.42)
        first, second, third = show["episodes"]
        self.assertEqual(first["progress"], 1.0)
        self.assertEqual(third["progress"], 0.0)
        self.assertEqual(second, {"seasonNumber": 1, "episodeNumber": 2, "code": "S01E02",
                                  "title": "Episode Two", "status": "downloading",
                                  **{key: value for key, value in torrent.items() if key != "name"}})

    def test_cancel_and_library_delete_clear_only_the_selected_show(self):
        episodes = [{"id": i, "seasonNumber": 1, "episodeNumber": i} for i in range(1, 4)]
        self.store.enqueue_tv_episodes(8, 16, "Other Show", None, episodes)
        for identity in ({"tmdbId": "15"}, {"seriesId": 7}):
            self.store.enqueue_tv_episodes(7, 15, "Snowfall", None, episodes)
            self.store.update_tv_episode_status(7, 1, 1, "downloading")
            self.store.update_tv_episode_status(7, 1, 2, "searching")
            self.assertTrue(self.call("/api/tv/queue/cancel", identity)["ok"])
            self.assertEqual(self.store.tv_queue_rows(15), [])
            self.assertIn(("tv", "episode/monitor", {"method": "PUT", "timeout": 3,
                                                      "payload": {"episodeIds": [2, 3], "monitored": False}}),
                          self.services.calls)
        self.store.enqueue_tv_episodes(7, 15, "Snowfall", None, episodes)
        result = self.call("/api/library/delete", {"mediaType": "tv", "tmdbId": 15})
        self.assertTrue(result["deleted"]["arr"])
        self.assertEqual(self.store.tv_queue_rows(15), [])
        self.assertEqual(len(self.store.tv_queue_rows(16)), 3)

    def test_season_pack_stream_uses_its_episode_file(self):
        h = "a" * 40
        self.store.enqueue_tv_episodes(7, 15, "Snowfall", None, [
            {"id": 31, "seasonNumber": 1, "episodeNumber": 1},
            {"id": 32, "seasonNumber": 1, "episodeNumber": 2},
        ])
        playlist = self.root / "index.m3u8"
        playlist.write_text("#EXTM3U")
        files = [{"numbers": [(1, i)], "hash": h, "streamKey": f"{h}-{i}", "progress": progress,
                  "filePath": f"episode{i}.mkv", "readyToStart": ready,
                  "streamPath": f"/stream/{h}-{i}/index.m3u8"}
                 for i, progress, ready in [(1, 1.0, True), (2, 0.42, True)]]
        with (
            patch.dict(playnow.torrent_statuses, {h: {"name": "Snowfall.S01.1080p", "progress": 0.65}}),
            patch.dict(playnow.torrent_episode_statuses, {h: files}),
            patch.object(playnow, "ensure_hls_session", return_value=self.root) as hls,
        ):
            show, = self.call("/api/status")["tvQueues"]
            self.assertEqual([ep["progress"] for ep in show["episodes"]], [1.0, 0.42])
            path = show["episodes"][1]["streamPath"]
            self.assertTrue(show["episodes"][1]["readyToStart"])
            self.assertEqual(self.call(path), b"#EXTM3U\n")
            hls.assert_called_once_with(f"{h}-2", "episode2.mkv")

    def test_import_recommendations_preferences_and_subtitles(self):
        run = self.call("/api/import/netflix", b"Title,Date\nExample,12/30/25\n",
                        headers={"Content-Type": "text/csv"})
        self.assertEqual(run["imported"], 1)
        self.assertEqual(self.call("/api/import/runs")["runs"][0]["source"], "netflix")
        self.assertEqual(self.call("/api/recommendations")["shelves"][0]["title"], "Top Picks For You")
        self.assertEqual(self.call("/api/preferences/device?deviceId=tv")["hdr"], "auto")
        self.call("/api/preferences/device", {"deviceId": "tv", "hdr": "off"})
        result = self.call("/api/playback/plan", {
            "deviceId": "tv", "device": {"supportsHdr": True}, "media": {"hdr": "HDR10"},
            "subtitles": [{"language": "en", "external": True, "codec": "srt"}],
        })
        self.assertTrue(result["toneMap"])
        self.assertTrue(result["subtitle"]["external"])
        self.assertFalse(self.call("/api/subtitles/status")["configured"])

    def test_hls_playlist_and_segment_are_authenticated(self):
        folder = self.root / "hls"
        folder.mkdir()
        (folder / "index.m3u8").write_text("#EXTM3U\n#EXTINF:4.0,\nseg_00000.ts\n")
        (folder / "seg_00000.ts").write_bytes(b"synthetic segment")
        torrent_hash = "a" * 40
        path = f"/stream/{torrent_hash}/"
        with patch.dict(playnow.torrent_statuses, {torrent_hash: {"filePath": "synthetic.mp4"}}):
            with patch.object(playnow, "ensure_hls_session", return_value=folder):
                playlist = self.call(path + "index.m3u8").decode()
                segment = playlist.splitlines()[-1]
                self.assertEqual(self.call(path + segment, auth=False), b"synthetic segment")
                self.call(path + "seg_00000.ts", auth=False, expected=401)
                self.call(path + "../index.m3u8", expected=404)
