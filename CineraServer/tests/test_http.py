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

    def user(self, token):
        return {"Id": "local-user", "Name": "Local viewer"}

    def jellyfin(self, path, token, **options):
        self.calls.append(("jellyfin", path, options))
        if "/Items?" in path:
            return {"Items": [{"Id": "local-film", "Name": "Example", "Type": "Movie",
                               "ProviderIds": {"Tmdb": "121"}, "Genres": ["Drama"],
                               "ProductionYear": 2020, "UserData": {"Played": True}}]}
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
            return [{"id": 32, "seasonNumber": 1, "episodeNumber": 2}]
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
        temp = tempfile.TemporaryDirectory()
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

    def test_health_auth_options_and_info(self):
        self.assertTrue(self.call("/health", auth=False)["ok"])
        self.assertEqual(self.call("/api/server/info", auth=False, expected=401)["error"], "unauthorized")
        self.assertEqual(self.call("/api/server/info")["name"], "Cinera Server")
        self.assertEqual(self.call("/api/history", auth=False, method="OPTIONS", expected=204), b"")
        self.assertIn("entries", self.call("/api/history", auth=False,
                                          headers={"Authorization": f'MediaBrowser Token="{self.token}"'}))
        query = urllib.parse.urlencode({"ApiKey": self.token})
        self.assertEqual(self.call("/api/status?" + query, auth=False)["completedTmdbIds"], ["movie-121"])

    def test_handoff_takeover_and_completion(self):
        self.call("/api/handoff/takeover", {"deviceId": "other"}, expected=404)
        heartbeat = {"deviceId": "client", "title": "Example", "itemId": "local-film",
                     "positionSeconds": 99, "durationSeconds": 100, "isPlaying": False}
        self.assertFalse(self.call("/api/handoff/heartbeat", heartbeat)["shouldPause"])
        current = self.call("/api/handoff/current")["active"]
        self.assertEqual((current["deviceId"], current["positionSeconds"]), ("client", 99))
        handoff = {"deviceId": "other", "deviceName": "TV", "reuseStream": True}
        self.assertEqual(self.call("/api/handoff/takeover", handoff)["session"]["deviceId"], "client")
        pause = self.call("/api/handoff/heartbeat", heartbeat)
        self.assertEqual((pause["shouldPause"], pause["preserveEncoding"], pause["handedOffTo"]),
                         (True, True, "TV"))
        self.call("/api/handoff/clear", {"deviceId": "other"})
        self.assertIsNone(self.call("/api/handoff/current")["active"])
        self.assertEqual(self.call("/api/history")["watchedTmdbIds"], [121])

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
            "tvdbId": 16, "episodes": [{"seasonNumber": 1, "episodeNumber": 2}],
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
