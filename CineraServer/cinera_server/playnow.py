"""The PlayNow torrent poller and HLS streamer."""

from __future__ import annotations

import http.cookiejar
import json
import logging
import os
import re
import shutil
import subprocess
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

QBIT_URL = os.environ.get("QBIT_URL", "").rstrip("/")
QBIT_USER = os.environ.get("QBIT_USER", "")
QBIT_PASS = os.environ.get("QBIT_PASS", "")
JELLYFIN_URL = os.environ.get("JELLYFIN_URL", "").rstrip("/")
JELLYFIN_API_KEY = os.environ.get("JELLYFIN_API_KEY", "")
TORRENTS_ROOT = Path(os.environ.get("TORRENTS_ROOT", "/data/torrents"))
HLS_ROOT = Path(os.environ.get("HLS_ROOT", "/tmp/cinera-hls"))
VIDEO_EXTS = {".mkv", ".mp4", ".m4v", ".avi", ".mov", ".webm", ".ts"}


def clean_release_title(raw: str) -> str:
    if not raw:
        return ""
    s = re.sub(r"\[[^\]]*\]", " ", raw)
    s = re.sub(r"\b(2160p|1080p|720p|4K|UHD|WEB[-.]?DL|WEBRip|BluRay|BDRip|HDR10?\+?|DV|DoVi|HEVC|x265|x264|H\.?265|H\.?264|10bit|AAC|DDP5\.?1|DD5\.?1|Atmos|TrueHD|YTS(\.MX|\.GG|\.BZ)?|YIFY|RARBG|EXTENDED|REMASTERED|PROPER|REPACK)\b.*", "", s, flags=re.I)
    s = s.replace(".", " ")
    s = re.sub(r"\s+", " ", s).strip().rstrip(" ([–—-:.")
    return s or raw


# Shared state
state_lock = threading.Lock()
torrent_statuses = {}  # hash -> dict
torrent_episode_statuses = {}  # hash -> season pack file statuses
duration_cache = {}    # hash -> float seconds
hls_sessions = {}      # hash -> {proc, dir, last_access, file_path}

cj = http.cookiejar.CookieJar()
qbit_opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))


def qbit_login():
    data = urllib.parse.urlencode({"username": QBIT_USER, "password": QBIT_PASS}).encode()
    req = urllib.request.Request(f"{QBIT_URL}/api/v2/auth/login", data=data, method="POST")
    with qbit_opener.open(req, timeout=8) as r:
        return r.status == 200


def qbit_get(path):
    for attempt in range(2):
        try:
            with qbit_opener.open(f"{QBIT_URL}{path}", timeout=8) as r:
                return json.loads(r.read().decode())
        except Exception:
            if attempt == 0:
                qbit_login()
            else:
                raise


def qbit_post(path, params):
    data = urllib.parse.urlencode(params).encode()
    for attempt in range(2):
        try:
            req = urllib.request.Request(f"{QBIT_URL}{path}", data=data, method="POST")
            with qbit_opener.open(req, timeout=8) as r:
                return r.status == 200
        except Exception:
            if attempt == 0:
                qbit_login()
            else:
                return False


def find_video_file(torrent: dict) -> Path | None:
    content_path = torrent.get("content_path") or ""
    save_path = torrent.get("save_path") or ""
    name = Path(torrent.get("name") or "").name
    candidates = []
    if content_path:
        candidates.append(Path(content_path))
    if name:
        if save_path:
            candidates.append(Path(save_path) / name)
        candidates.extend(TORRENTS_ROOT / sub / name for sub in ("incomplete", "movies", "tv"))

    best_file = None
    best_size = -1
    for c in candidates:
        if not c.resolve().is_relative_to(TORRENTS_ROOT.resolve()):
            continue
        if c.is_file() and c.suffix.lower() in VIDEO_EXTS:
            sz = c.stat().st_size
            if sz > best_size:
                best_size = sz
                best_file = c
        elif c.is_dir():
            for f in c.rglob("*"):
                if (f.is_file() and f.resolve().is_relative_to(TORRENTS_ROOT.resolve())
                        and f.suffix.lower() in VIDEO_EXTS and "sample" not in f.name.lower()):
                    sz = f.stat().st_size
                    if sz > best_size:
                        best_size = sz
                        best_file = f
    return best_file


def release_episode_numbers(name):
    return [(int(match[1]), int(episode))
            for match in re.finditer(r"(?<![a-z0-9])s(\d{1,3})((?:[ ._-]*e\d{1,4})+)(?![a-z0-9])",
                                     name, re.I)
            for episode in re.findall(r"e(\d+)", match[2], re.I)]


def prioritized_episode_files(torrent_hash):
    files = qbit_get(f"/api/v2/torrents/files?hash={torrent_hash}") or []
    episodes = []
    for file in files:
        path = Path(file["name"])
        if path.suffix.lower() not in VIDEO_EXTS or re.search(r"[ ._-]sample$", path.stem, re.I):
            continue
        numbers = release_episode_numbers(path.stem)
        if numbers:
            episodes.append({**file, "numbers": numbers})
    if len(episodes) < 2 or len({num for file in episodes for num in file["numbers"]}) < 2:
        return []
    episodes.sort(key=lambda file: (min(file["numbers"]), file["index"]))
    incomplete = [file for file in episodes if file["progress"] < 0.999]
    for priority, targets in ((7, incomplete[:1]), (6, incomplete[1:2]), (1, incomplete[2:])):
        ids = [str(file["index"]) for file in targets if file.get("priority") != priority]
        if ids:
            try:
                qbit_post("/api/v2/torrents/filePrio",
                          {"hash": torrent_hash, "id": "|".join(ids), "priority": priority})
            except OSError as exc:
                logging.warning("PlayNow file priority update failed (%s)", type(exc).__name__)
    return episodes


def pack_file_path(torrent, name):
    relative = Path(name)
    if relative.is_absolute() or ".." in relative.parts:
        return None
    candidates = [Path(torrent[key]) / relative for key in ("save_path", "download_path") if torrent.get(key)]
    if torrent.get("content_path"):
        root = Path(torrent["content_path"])
        candidates.append(root / relative)
        if relative.parts[0] == root.name:
            candidates.append(root.parent / relative)
    for base in candidates:
        for path in (base, base.with_name(base.name + ".!qB")):
            if path.resolve().is_relative_to(TORRENTS_ROOT.resolve()) and path.is_file():
                return path
    return None


def pack_episode_statuses(torrent, files, pieces):
    statuses = []
    for file in files:
        key = f"{torrent['hash']}-{file['index']}"
        path = pack_file_path(torrent, file["name"])
        progress = file["progress"]
        start, end = file.get("piece_range") or (0, -1)
        states = pieces[start:end + 1] if 0 <= start <= end < len(pieces) else ()
        leading = 0
        for state in states:
            if state != 2:
                break
            leading += 1
        contiguous = leading / len(states) if states else 0
        edges_ready = bool(states and all(state == 2 for state in states[:2]) and states[-1] == 2)
        speed = float(torrent.get("dlspeed") or 0)
        _, ready, _ = compute_threshold(file["size"], speed, 2700, contiguous, edges_ready)
        statuses.append({
            "numbers": file["numbers"],
            "hash": torrent["hash"],
            "streamKey": key,
            "filePath": str(path) if path else None,
            "progress": progress,
            "dlspeed": speed,
            "eta": torrent.get("eta"),
            "readyToStart": bool(path and (progress >= 1 or ready)),
            "streamPath": f"/stream/{key}/index.m3u8" if path else None,
        })
    return statuses


def queue_torrents():
    # Called with state_lock held. The legacy status items are never modified.
    return [{**torrent, "episodeFiles": torrent_episode_statuses.get(h, [])}
            for h, torrent in torrent_statuses.items()]


def stream_status(key):
    # Called with state_lock held.
    if key in torrent_statuses:
        return torrent_statuses[key]
    torrent_hash, _, _ = key.partition("-")
    return next((file for file in torrent_episode_statuses.get(torrent_hash, ())
                 if file["streamKey"] == key), {})


def probe_duration(h: str, file_path: Path) -> float | None:
    if h in duration_cache:
        return duration_cache[h]
    try:
        out = subprocess.check_output(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", str(file_path)],
            timeout=6,
            stderr=subprocess.DEVNULL,
        ).decode().strip()
        dur = float(out)
        if dur > 60:
            duration_cache[h] = dur
            return dur
    except Exception:
        pass
    return None


def compute_threshold(size: float, dlspeed: float, duration: float, contiguous: float, first_last_ready: bool):
    # Average media bitrate (bytes/sec). Default 2h movie if duration not probed yet.
    dur = duration if (duration and duration > 60) else 7200.0
    bitrate = max(size / dur, 200_000.0)

    if dlspeed >= bitrate * 1.25:
        # Downloading faster than playback: ~5% (or ~2.5 min) head-start is plenty
        threshold = min(max(150.0 / dur, 0.04), 0.12)
    elif dlspeed > 50_000:
        # Slower than playback: wait until remaining download finishes before movie ends + 4% safety
        threshold = 1.0 - (dlspeed / (bitrate * 1.15)) + 0.04
        threshold = min(max(threshold, 0.06), 0.96)
    else:
        threshold = 0.99

    ready = bool(first_last_ready and contiguous >= threshold)
    secs_until = None
    if not ready and dlspeed > 10_000:
        needed_bytes = max(threshold - contiguous, 0.0) * size
        secs_until = int(needed_bytes / dlspeed)
    return round(threshold, 4), ready, secs_until


_jf_refresh_lock = threading.Lock()
_last_jf_refresh_ts = 0.0

def trigger_jellyfin_refresh_delayed():
    if not JELLYFIN_URL or not JELLYFIN_API_KEY:
        return

    def _worker():
        global _last_jf_refresh_ts
        hdr = {
            "Authorization": f'MediaBrowser Client="Cinera", Device="Server", DeviceId="playnow-refresh", Version="1.0", Token="{JELLYFIN_API_KEY}"'
        }
        for delay in (8, 25):
            time.sleep(delay)
            with _jf_refresh_lock:
                now = time.time()
                if now - _last_jf_refresh_ts < 6:
                    continue
                _last_jf_refresh_ts = now
            try:
                req = urllib.request.Request(f"{JELLYFIN_URL}/Library/Refresh", method="POST", headers=hdr)
                with urllib.request.urlopen(req, timeout=8):
                    pass
            except (OSError, ValueError) as exc:
                logging.warning("PlayNow library refresh failed (%s)", type(exc).__name__)
    threading.Thread(target=_worker, daemon=True).start()

def poller_loop(stop: threading.Event, advance_queues=None):
    prev_active_hashes = set()
    file_cache = {}
    queue_worker = None
    last_advance = float("-inf")

    def run_queue_update(items):
        try:
            advance_queues(items)
        except Exception as exc:
            logging.warning("TV queue polling failed (%s)", type(exc).__name__)

    while not stop.is_set():
        queue_items = None
        try:
            torrents = qbit_get("/api/v2/torrents/info") if QBIT_URL else []
            next_map = {}
            next_episodes = {}
            for t in torrents:
                h = t.get("hash")
                if not h or not re.fullmatch(r"[a-fA-F0-9]{40}(?:[a-fA-F0-9]{24})?", h):
                    continue
                prog = float(t.get("progress") or 0.0)
                st = (t.get("state") or "").lower()
                is_active_dl = prog < 0.999 and not (st.endswith("up") or st == "uploading")
                if not is_active_dl:
                    continue

                # Auto-enable sequential download + first/last piece priority!
                if not t.get("seq_dl"):
                    qbit_post("/api/v2/torrents/toggleSequentialDownload", {"hashes": h})
                if not t.get("f_l_piece_prio"):
                    qbit_post("/api/v2/torrents/toggleFirstLastPiecePrio", {"hashes": h})

                # Piece states: 0 = not downloaded, 1 = downloading, 2 = downloaded
                pieces = []
                try:
                    pieces = qbit_get(f"/api/v2/torrents/pieceStates?hash={h}")
                except Exception:
                    pass

                total_p = len(pieces)
                first_last_ready = False
                contiguous = 0.0
                if total_p >= 4:
                    first_last_ready = (pieces[0] == 2 and pieces[1] == 2 and pieces[-1] == 2)
                    lead = 0
                    for p in pieces:
                        if p == 2:
                            lead += 1
                        else:
                            break
                    contiguous = lead / total_p

                name = t.get("name") or ""
                category = (t.get("category") or "").lower()
                if re.search(r"(?<![a-z0-9])(?:s\d{1,3}|season[ ._-]*\d+)", name, re.I) or (
                        "sonarr" in category or "tv" in category):
                    now = time.monotonic()
                    checked, files = file_cache.get(h, (float("-inf"), []))
                    if now - checked >= 30:
                        try:
                            files = prioritized_episode_files(h)
                        except (OSError, ValueError, TypeError, KeyError) as exc:
                            logging.warning("PlayNow episode file lookup failed (%s)", type(exc).__name__)
                        file_cache[h] = (now, files)
                    if files:
                        try:
                            next_episodes[h] = pack_episode_statuses(t, files, pieces)
                        except (OSError, ValueError, TypeError, KeyError) as exc:
                            logging.warning("PlayNow episode file status failed (%s)", type(exc).__name__)

                vfile = find_video_file(t)
                dur = probe_duration(h, vfile) if (vfile and first_last_ready) else duration_cache.get(h)
                size = float(t.get("size") or 0.0)
                dlspeed = float(t.get("dlspeed") or 0.0)
                threshold, ready, secs_until = compute_threshold(size, dlspeed, dur or 7200.0, contiguous, first_last_ready)

                # File must exist on disk to actually stream
                if not vfile:
                    ready = False

                next_map[h] = {
                    "hash": h,
                    "name": t.get("name") or "",
                    "displayTitle": clean_release_title(t.get("name") or ""),
                    "size": size,
                    "progress": prog,
                    "contiguousProgress": round(contiguous, 4),
                    "firstLastReady": first_last_ready,
                    "readyThreshold": threshold,
                    "readyToStart": ready,
                    "secondsUntilReady": secs_until,
                    "dlspeed": dlspeed,
                    "eta": t.get("eta"),
                    "seeders": t.get("num_seeds"),
                    "state": t.get("state"),
                    "durationSeconds": dur,
                    "filePath": str(vfile) if vfile else None,
                    "streamPath": f"/stream/{h}/index.m3u8" if vfile else None,
                }

            # Detect torrents that just transitioned from active downloading -> 100% completed
            completed_now = []
            for t in torrents:
                h = t.get("hash")
                if h and h in prev_active_hashes and float(t.get("progress") or 0.0) >= 0.999:
                    completed_now.append(t.get("name") or h)
            prev_active_hashes = set(next_map.keys())
            if completed_now:
                trigger_jellyfin_refresh_delayed()

            now = time.monotonic()
            file_cache = {h: entry for h, entry in file_cache.items() if h in next_map or now - entry[0] < 30}
            with state_lock:
                torrent_statuses.clear()
                torrent_statuses.update(next_map)
                torrent_episode_statuses.clear()
                torrent_episode_statuses.update(next_episodes)
                queue_items = queue_torrents()

            # Reap idle HLS sessions (> 180s idle)
            now = time.time()
            with state_lock:
                stale = [h for h, s in hls_sessions.items() if now - s["last_access"] > 180]
                for h in stale:
                    sess = hls_sessions.pop(h)
                    sess["proc"].terminate()
                    shutil.rmtree(sess["dir"], ignore_errors=True)
        except Exception as e:
            logging.warning("PlayNow poll failed (%s)", type(e).__name__)
        now = time.monotonic()
        if advance_queues and now - last_advance >= 11 and (queue_worker is None or not queue_worker.is_alive()):
            last_advance = now
            queue_worker = threading.Thread(target=run_queue_update, args=(queue_items,), daemon=True)
            queue_worker.start()
        stop.wait(4)


def ensure_hls_session(h: str, file_path: str) -> Path:
    with state_lock:
        existing = hls_sessions.get(h)
        out_dir = HLS_ROOT / h
        playlist = out_dir / "index.m3u8"
        # The poller retains only active downloads. A missing status can mean
        # the torrent finished while an existing playlist is still in use.
        status = stream_status(h)
        downloading = status.get("progress", 1.0) < 0.999
        reusable = existing and existing["file_path"] == file_path and (
            existing["proc"].poll() is None or (not downloading and playlist.is_file())
        )
        if reusable:
            proc = existing["proc"]
            existing["last_access"] = time.time()
        elif file_path:
            if existing and existing["proc"].poll() is None:
                existing["proc"].terminate()
                existing["proc"].wait(timeout=5)
            shutil.rmtree(out_dir, ignore_errors=True)
            out_dir.mkdir(parents=True, exist_ok=True)
            proc = _start_hls(file_path, out_dir, playlist)
            hls_sessions[h] = {"proc": proc, "dir": out_dir, "last_access": time.time(),
                               "file_path": file_path}
        else:
            return out_dir

    # A concurrent client must wait for the same first playlist.
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        if playlist.is_file() or proc.poll() is not None:
            break
        time.sleep(0.3)
    return out_dir


def _start_hls(file_path: str, out_dir: Path, playlist: Path) -> subprocess.Popen:
    # Fast HLS transcode compatible with the clients' existing player paths.
    cmd = [
        "ffmpeg", "-hide_banner", "-loglevel", "warning",
        "-fflags", "+genpts+discardcorrupt",
        "-i", file_path,
        "-map", "0:v:0", "-map", "0:a:0?",
        "-c:v", "libx264", "-preset", "ultrafast", "-crf", "22", "-pix_fmt", "yuv420p",
        "-g", "48", "-keyint_min", "48", "-sc_threshold", "0",
        "-c:a", "aac", "-ac", "2", "-b:a", "192k",
        "-f", "hls",
        "-hls_time", "4",
        "-hls_list_size", "0",
        "-hls_playlist_type", "event",
        "-hls_flags", "independent_segments+append_list",
        "-hls_segment_filename", str(out_dir / "seg_%05d.ts"),
        str(playlist),
    ]
    return subprocess.Popen(cmd)
