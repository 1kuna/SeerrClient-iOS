import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cinera_server import playnow
from cinera_server.db import Store
from cinera_server.playback_profile import plan_playback, select_subtitle
from cinera_server.recommendations import recommend
from cinera_server.release_scorer import score_release


class PlayNowTitleTests(unittest.TestCase):
    def test_release_display_titles(self):
        for release, title in [
            ("The Odyssey (2026) (2160p UHD BluRay REMUX)", "The Odyssey (2026)"),
            ("The Odyssey (2026) [ -: .1080p WEB-DL", "The Odyssey (2026)"),
            ("Snowfall S01E01 Pilot 1080p DSNP WEB-DL DDP5 1 H 264-Kitsune", "Snowfall S01E01 Pilot"),
        ]:
            with self.subTest(release=release):
                self.assertEqual(playnow.clean_release_title(release), title)


class ReleaseScorerTests(unittest.TestCase):
    def test_capture_and_junk_tags(self):
        titles = [
            "Wicked.2024.1080p.HDCAM.x264.COLLECTiVE",
            "Deadpool.and.Wolverine.2024.1080p.CAM.x264",
            "Dune.Part.Two.2024.1080p.HDTS.x264",
            "Jurassic.World.Rebirth.2025.1080p.TELESYNC.X264",
            "Gladiator.II.2024.1080p.TS.x265",
            "The.Dark.Knight.2008.TC.XViD",
            "The.Matrix.1999.WORKPRINT.XviD",
            "Interstellar.2014.DVDSCR.XviD",
            "The.Revenant.2015.SCREENER.720p",
            "Inception.2010.R5.XviD",
            "The.Batman.2022.1080p.HC.WEB-DL",
            "Tenet.2020.1080p.KORSUB.WEBRip",
            "Avatar.2009.1080p.3D.BluRay",
            "Gravity.2013.1080p.HSBS.BluRay",
            "Example.2024.720p.TSRip.x264.AAC",
            "Example (2024) TeleSynch 720p HEVC",
            "Example.2024.1080p.HDCAMRip.x264",
            "Example.2024.1080p.HQCAM.x264",
            "Example.2024.NEWCAM.1080p.HEVC",
        ]
        for title in titles:
            with self.subTest(title=title):
                self.assertTrue(score_release({"title": title, "seeders": 30})["blocked"])

    def test_transport_stream_extension_is_not_a_capture_tag(self):
        stem = "Example.2020.1080p.WEB-DL.x264"
        for extension in ("mkv", "mp4", "m4v", "avi", "ts", "webm", "TS"):
            with self.subTest(extension=extension):
                result = score_release({"title": f"{stem}-NTb.{extension}"})
                self.assertFalse(result["blocked"])
                self.assertEqual((result["source"], result["group"]), ("WEB-DL", "ntb"))
        self.assertTrue(score_release({"title": f"{stem}.TS.mkv"})["blocked"])

    def test_clean_release_tags(self):
        titles = [
            ("Cam.2018.1080p.NF.WEB-DL.DDP5.1.H264-NTb", 1080, "WEB-DL", "SDR"),
            ("Parasite.2019.2160p.UHD.BluRay.REMUX.HDR.HEVC.DTS-HD.MA.5.1-FraMeSToR", 2160, "Remux", "HDR10"),
            ("Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.HDR.HEVC.TrueHD.Atmos.7.1-FraMeSToR", 2160, "Remux", "Dolby Vision"),
            ("The.Batman.2022.2160p.HDR10+.WEB-DL.H265", 2160, "WEB-DL", "HDR10+"),
            ("Andor.S01E01.2160p.DSNP.WEB-DL.DDP5.1.Atmos.DV.H265-FLUX", 2160, "WEB-DL", "Dolby Vision"),
            ("Severance.S02E01.2160p.ATVP.WEB-DL.DDP5.1.Atmos.HDR.H265-NTb", 2160, "WEB-DL", "HDR10"),
            ("Fallout.S01E01.1080p.AMZN.WEB-DL.DDP5.1.H.264-FLUX", 1080, "WEB-DL", "SDR"),
            ("Oppenheimer.2023.2160p.MA.WEB-DL.DV.HDR.H265-FLUX", 2160, "WEB-DL", "Dolby Vision"),
            ("Arrival.2016.1080p.BluRay.x264.DTS-HD.MA.7.1", 1080, "BluRay", "SDR"),
            ("Barbie.2023.1080p.WEBRip.x264.AAC", 1080, "WEBRip", "SDR"),
            ("Top.Gun.Maverick.2022.2160p.BluRay.DTS-X.7.1.x265", 2160, "BluRay", "SDR"),
            ("The.Menu.2022.720p.WEBRip.x264.AAC", 720, "WEBRip", "SDR"),
        ]
        for title, resolution, source, hdr in titles:
            with self.subTest(title=title):
                result = score_release({"title": title, "seeders": 1})
                self.assertFalse(result["blocked"])
                self.assertEqual((result["resolution"], result["source"], result["hdr"]),
                                 (resolution, source, hdr))
        atmos = score_release({"title": titles[4][0]})
        self.assertEqual((atmos["audio"], atmos["origin"], atmos["group"]),
                         ("DD+ Atmos", "DSNP", "flux"))

    def test_preference_reorders_compact_and_max(self):
        compact = {"title": "Dune.2021.2160p.ATVP.WEB-DL.DV.HDR.H265-FLUX",
                   "size": 13_000_000_000, "seeders": 45}
        remux = {"title": "Dune.2021.2160p.BluRay.REMUX.DV.TrueHD.Atmos-FraMeSToR",
                 "size": 69_000_000_000, "seeders": 45}
        hd = {"title": "Dune.2021.1080p.BluRay.x264-NTb", "size": 8_000_000_000, "seeders": 45}
        score = lambda release, preset: score_release(release, preset)["score"]
        self.assertGreater(score(compact, "4k_compact"), score(remux, "4k_compact"))
        self.assertGreater(score(remux, "4k_max"), score(compact, "4k_max"))
        self.assertGreater(score(hd, "1080p"), score(compact, "1080p"))

    def test_seed_health_hdr_repack_and_group(self):
        compact = {"title": "Example.2022.2160p.NF.WEB-DL.HDR.HEVC-NTb",
                   "size": 9_000_000_000, "seeders": 7}
        score = lambda release, **options: score_release(release, **options)["score"]
        sdr = {**compact, "title": compact["title"].replace(".HDR", "")}
        self.assertGreater(score(compact), score(sdr))
        self.assertLess(score(compact, prefer_hdr=False), score(sdr, prefer_hdr=False))
        self.assertGreater(score({**compact, "seeders": 80}), score(compact))
        self.assertTrue(score_release({**compact, "seeders": 0})["blocked"])
        self.assertFalse(score_release({**compact, "seeders": 0, "protocol": "usenet"})["blocked"])
        self.assertGreater(score({**compact, "title": compact["title"] + ".REPACK", "releaseGroup": "NTb"}),
                           score(compact))
        self.assertGreater(score(compact), score({**compact, "releaseGroup": "YTS.MX"}))


class PlaybackTests(unittest.TestCase):
    def test_hdr_preference_and_direct_play(self):
        media = {"hdr": "Dolby Vision"}
        self.assertEqual(plan_playback(media, {"supportsHdr": True})["mode"], "direct_play")
        self.assertTrue(plan_playback(media, {})["toneMap"])
        self.assertFalse(plan_playback(media, {}, "on")["toneMap"])
        self.assertEqual(plan_playback(media, {"supportsHdr": True}, "off")["mode"], "transcode")
        self.assertFalse(plan_playback({"hdr": False}, {}, "off")["toneMap"])
        self.assertEqual(plan_playback(media, {"supportsDirectPlay": False}, "on")["mode"], "transcode")

    def test_forced_hdr_tone_maps_on_an_explicit_sdr_device(self):
        result = plan_playback({"hdr": "HDR10"}, {"supportsHdr": False}, "on")
        self.assertEqual(result["mode"], "transcode")
        self.assertTrue(result["toneMap"])
        self.assertFalse(result["outputHdr"])
        self.assertTrue(plan_playback({"hdr": "HDR10"}, {}, "on")["outputHdr"])

    def test_subtitle_precedence(self):
        embedded = {"Language": "eng", "Codec": "mov_text", "IsDefault": True}
        other = {"language": "fr", "external": True, "codec": "srt"}
        external = {"language": "en", "external": True, "codec": "srt"}
        self.assertEqual(select_subtitle([other, embedded, external]), external)
        self.assertEqual(select_subtitle([embedded]), embedded)
        self.assertEqual(select_subtitle([external, other], "fr"), other)
        self.assertIsNone(select_subtitle([other]))


def item(media_id, title, kind="movie", year=2020, genres=("Drama",)):
    return {"tmdbId": media_id, "title": title, "mediaType": kind, "year": year, "genres": list(genres)}


class PlayNowTests(unittest.TestCase):
    def test_exited_hls_restarts_during_download_and_reuses_after_completion(self):
        torrent_hash = "a" * 40
        with (
            tempfile.TemporaryDirectory(dir=".") as root,
            patch.object(playnow, "HLS_ROOT", Path(root)),
            patch.dict(playnow.hls_sessions, clear=True),
            patch.dict(playnow.torrent_statuses, {torrent_hash: {"progress": 0.5}}, clear=True),
        ):
            out_dir = Path(root) / torrent_hash
            out_dir.mkdir()
            playlist = out_dir / "index.m3u8"
            playlist.write_text("stale playlist")
            old_segment = out_dir / "seg_00000.ts"
            old_segment.touch()
            playnow.hls_sessions[torrent_hash] = {
                "file_path": "input.mkv", "proc": Mock(poll=Mock(return_value=0)),
            }

            def start(file_path, directory, target):
                self.assertFalse(old_segment.exists())
                self.assertFalse(target.exists())
                target.write_text("new playlist")
                return Mock(poll=Mock(return_value=None))

            with patch.object(playnow, "_start_hls", side_effect=start) as ffmpeg:
                self.assertEqual(playnow.ensure_hls_session(torrent_hash, "input.mkv"), out_dir)
                self.assertEqual(playlist.read_text(), "new playlist")
                playnow.ensure_hls_session(torrent_hash, "input.mkv")
                playnow.torrent_statuses[torrent_hash]["progress"] = 0.999
                playnow.hls_sessions[torrent_hash]["proc"].poll.return_value = 0
                playnow.ensure_hls_session(torrent_hash, "input.mkv")
                ffmpeg.assert_called_once_with("input.mkv", out_dir, playlist)


class SampleFetcher:
    def metadata(self, kind, media_id):
        return item(media_id, f"Anchor {media_id}", kind)

    def related(self, kind, media_id):
        results = [item(1, "Seen"), item(3, "Already on disk"), item(4, "Match"),
                   item(5, "Unresolved"), item(6, "Other genre", genres=("Action",))]
        return [{**row, "voteCount": 200} for row in results]

    def popular(self, kind):
        return [{**item(7, "Bestseller", kind), "voteCount": 200}]


class RecommendationTests(unittest.TestCase):
    def test_shelves_profile_and_exclusions(self):
        with tempfile.TemporaryDirectory() as folder:
            store = Store(Path(folder) / "cinera.db")
            store.record({**item(1, "Seen"), "source": "trakt", "completed": True,
                          "ts": "2026-12-26", "rating": 10})
            store.record({**item(2, "Earlier", genres=("Romance",)), "source": "letterboxd",
                          "completed": True, "ts": "2020-01-01", "rating": 5})
            store.record({"title": "Unresolved", "completed": True})
            results = recommend(store, SampleFetcher(), ["movie-3", "tv-7"],
                                datetime(2026, 12, 30, tzinfo=timezone.utc))
        rows = results["shelves"]
        self.assertEqual(rows[0]["title"], "Top Picks For You")
        self.assertEqual(rows[1]["title"], "Because You Loved Anchor 1")
        self.assertEqual([entry["tmdbId"] for entry in rows[1]["items"]], [4, 6])
        self.assertEqual([entry["tmdbId"] for entry in rows[0]["items"]], [4, 6, 7])
        self.assertGreater(results["profile"]["genres"]["Drama"], 1)
        self.assertIn(2020, results["profile"]["decades"])

    def test_release_scorer_blocks_underscore_ts_and_tv_year_mismatch(self):
        from cinera_server.integrations import matches_torrent
        underscored = score_release({"title": "Example.2020.1080p_TS", "size": 2_000_000_000, "seeders": 25})
        self.assertTrue(underscored["blocked"])
        self.assertIn("TS", underscored["blockReasons"])
        self.assertTrue(matches_torrent("The.Office.2005.S01E01.1080p.WEB-DL", "office", "tv", 2005))
        self.assertFalse(matches_torrent("The.Office.2001.S01E01.1080p.WEB-DL", "office", "tv", 2005))
        self.assertTrue(matches_torrent("The.Office.S01E01.1080p.WEB-DL", "office", "tv", 2005))
