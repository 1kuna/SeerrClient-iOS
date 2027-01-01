import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server import playnow
from cinera_server.db import Store
from cinera_server.integrations import Services, advance_tv_queues


class QueueTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = Store(Path(temp.name) / "cinera.db")
        self.services = Services()
        self.episodes = [
            {"id": i, "seasonNumber": 1, "episodeNumber": i, "hasFile": False}
            for i in range(1, 5)
        ]
        self.store.enqueue_tv_episodes(7, 15, "Snowfall", None, list(reversed(self.episodes)))
        arr = patch.object(self.services, "arr", side_effect=self.sonarr)
        self.arr = arr.start()
        self.addCleanup(arr.stop)
        self.clock = 1

    def sonarr(self, kind, path, **options):
        if path == "episode?seriesId=7":
            return [episode.copy() for episode in self.episodes]

    def advance(self, *torrents, elapsed=15):
        self.clock += elapsed
        with patch("cinera_server.integrations.time.monotonic", return_value=self.clock):
            advance_tv_queues(self.store, self.services, torrents)

    def searches(self):
        return [entry.kwargs["payload"]["episodeIds"][0] for entry in self.arr.call_args_list
                if entry.args[1] == "command"]

    def statuses(self):
        return [row["status"] for row in self.store.tv_queue_rows()]

    def test_waits_at_40_percent_then_opens_one_more_slot_at_80_percent(self):
        first = {"name": "Snowfall.2017.S01E01.1080p", "progress": 0.40}
        self.advance(first)
        self.assertEqual(self.searches(), [])
        self.assertEqual(self.statuses(), ["downloading", "queued", "queued", "queued"])

        first["progress"] = 0.80
        self.advance(first)
        self.assertEqual(self.searches(), [2])
        second = {"name": "Snowfall.S01E02.1080p", "progress": 0.95}
        self.advance(first, second)
        self.assertEqual(self.searches(), [2])
        self.assertEqual(self.statuses(), ["downloading", "downloading", "queued", "queued"])

        self.episodes[0]["hasFile"] = True
        self.advance(second)
        self.assertEqual(self.searches(), [2, 3])
        self.assertEqual(self.statuses(), ["completed", "downloading", "searching", "queued"])

    def test_library_import_opens_slot_even_without_matching_torrent(self):
        self.advance()
        self.assertEqual(self.searches(), [1])
        self.episodes[0]["hasFile"] = True
        self.advance(elapsed=12)
        self.assertEqual(self.searches(), [1])
        self.advance(elapsed=12)
        self.assertEqual(self.searches(), [1, 2])
        self.assertEqual(self.statuses(), ["completed", "searching", "queued", "queued"])
        episode_calls = [entry for entry in self.arr.call_args_list if entry.args[1].startswith("episode?")]
        self.assertEqual(len(episode_calls), 2)

    def test_timeout_advances_past_missing_episode(self):
        self.store.update_tv_episode_status(7, 1, 1, "searching", time.time() - 91)
        self.advance()
        self.assertEqual(self.searches(), [2])
        self.assertEqual(self.statuses(), ["failed", "searching", "queued", "queued"])

    def test_sonarr_error_keeps_search_for_retry(self):
        self.store.update_tv_episode_status(7, 1, 1, "searching", time.time() - 91)
        self.arr.side_effect = OSError("Sonarr timed out")
        self.advance()
        self.assertEqual(self.statuses(), ["searching", "queued", "queued", "queued"])
        self.arr.side_effect = self.sonarr
        self.advance()
        self.assertEqual(self.searches(), [2])

    def test_pack_advances_without_duplicate_episode_search(self):
        pack = {"name": "Snowfall.S01.1080p", "progress": 0.2, "episodeFiles": [
            {"numbers": [(1, 1)], "progress": 0.85},
            {"numbers": [(1, 2)], "progress": 0.11},
        ]}
        self.advance(pack)
        self.assertEqual(self.statuses(), ["downloading", "queued", "queued", "queued"])
        self.advance(pack)
        self.assertEqual(self.statuses(), ["downloading", "downloading", "queued", "queued"])
        self.advance(pack)
        self.assertEqual(self.searches(), [])

    def test_terminal_summary_prunes_after_last_episode_ages(self):
        for i in range(1, 5):
            self.store.update_tv_episode_status(7, 1, i, "completed" if i != 3 else "failed")
        self.advance()
        self.assertEqual(self.statuses(), ["completed", "completed", "failed", "completed"])
        with patch("cinera_server.integrations.time.time", return_value=time.time() + 91):
            self.advance()
        self.assertEqual(self.statuses(), [])

    def test_reenqueue_preserves_active_and_completed_rows(self):
        self.store.update_tv_episode_status(7, 1, 1, "completed")
        self.store.update_tv_episode_status(7, 1, 2, "downloading")
        self.store.update_tv_episode_status(7, 1, 3, "searching", 10)
        self.store.update_tv_episode_status(7, 1, 4, "failed")
        reloaded = Store(self.store.path)
        reloaded.enqueue_tv_episodes(7, 15, "Snowfall", None, list(reversed(self.episodes)))
        rows = reloaded.tv_queue_rows(15)
        self.assertEqual([row["status"] for row in rows], ["completed", "downloading", "searching", "queued"])
        self.assertEqual(rows[2]["search_started_at"], 10)


class SeasonPackTests(unittest.TestCase):
    def test_prioritizes_earliest_incomplete_files_by_episode_order(self):
        h = "a" * 40
        files = [
            {"index": i, "name": f"Snowfall/Snowfall.S01E{ep:02d}.mkv", "progress": progress, "priority": 7}
            for i, ep, progress in [(2, 4, 0.02), (3, 1, 1.0), (4, 2, 0.42), (5, 10, 0.0), (6, 3, 0.3)]
        ] + [{"index": 0, "name": "Snowfall.S01E01.sample.mkv", "progress": 0.0, "priority": 1}]
        files[2]["priority"] = 1
        endpoint = "/api/v2/torrents/filePrio"
        with patch.object(playnow, "qbit_get", return_value=files) as get, patch.object(playnow, "qbit_post") as post:
            ordered = playnow.prioritized_episode_files(h)
        self.assertEqual([file["index"] for file in ordered], [3, 4, 6, 2, 5])
        get.assert_called_once_with(f"/api/v2/torrents/files?hash={h}")
        self.assertEqual(post.call_args_list, [
            call(endpoint, {"hash": h, "id": "4", "priority": 7}),
            call(endpoint, {"hash": h, "id": "6", "priority": 6}),
            call(endpoint, {"hash": h, "id": "2|5", "priority": 1}),
        ])

    def test_pack_play_now_checks_each_files_own_pieces_and_path(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            files = []
            for i, indices in [(1, [0, 3]), (2, [4, 7])]:
                name = f"Snowfall.S01E{i:02d}.mkv"
                (root / name).touch()
                files.append({"index": i, "name": name, "numbers": [(1, i)],
                              "size": 100_000_000, "progress": 0.75, "piece_range": indices})
            torrent = {"hash": "a" * 40, "save_path": temp, "dlspeed": 12_000_000}
            with patch.object(playnow, "TORRENTS_ROOT", root):
                first, second = playnow.pack_episode_statuses(torrent, files, [2, 2, 0, 2, 2, 2, 2, 0])
            self.assertTrue(first["readyToStart"])
            self.assertFalse(second["readyToStart"])
            self.assertEqual(first["filePath"], str(root / files[0]["name"]))
            self.assertEqual(second["filePath"], str(root / files[1]["name"]))
