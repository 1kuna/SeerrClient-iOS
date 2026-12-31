"""Score release names using TRaSH Guides categories and local preset weights."""

import math
import re

PRESETS = {
    "4k_compact": (2160, 5, 18),
    "1080p": (1080, 2, 15),
    "4k_max": (2160, 12, 100),
}

JUNK = re.compile(
    r"(?<![\w])(?:(?:(?:HD|HQ|NEW)[ ._-]?)?CAM(?:[ ._-]?RIP)?|"
    r"(?:HD[ ._-]?)?(?:TS|TC)(?:RIP)?|TELE[ ._-]?SYNCH?|TELE[ ._-]?CINE|"
    r"(?:DVD|BD)?SCR(?:EENER)?|WORK[ ._-]?PRINT|R5|"
    r"HC|HARDSUB(?:BED)?|HARDCODED|KOR[ ._-]?SUB(?:S)?|3D|HSBS|HOU|MVC)(?![\w])",
    re.I,
)
SOURCE = (
    ("Remux", r"\bREMUX\b", 28),
    ("BluRay", r"\b(?:BLU[ ._-]?RAY|BDRIP|BRRIP)\b", 20),
    ("WEB-DL", r"\bWEB[ ._-]?DL\b", 15),
    ("WEBRip", r"\bWEB[ ._-]?RIP\b", 6),
)
HDR = (
    ("Dolby Vision", r"\b(?:DV|DOVI|DOLBY[ ._-]?VISION)\b", 15),
    ("HDR10+", r"\bHDR10(?:\+|PLUS\b)", 12),
    ("HDR10", r"\bHDR(?:10)?\b", 9),
)
AUDIO = (
    ("TrueHD Atmos", r"\bTRUE[ ._-]?HD\b.*\bATMOS\b", 12),
    ("DTS:X", r"\bDTS[ ._:-]?X\b", 11),
    ("DD+ Atmos", r"\b(?:DDP|DD\+|E[ ._-]?AC3)[ ._-]?\d?.?\d?[ ._-]*ATMOS\b", 8),
    ("DTS-HD MA", r"\bDTS[ ._-]?HD[ ._-]?MA\b", 7),
)
ORIGIN = re.compile(r"\b(ATVP|NF|AMZN|DSNP|MA)\b", re.I)
TRUSTED = {"flux", "ntb", "hallowed", "framestor", "epsilon", "don", "ctrlhd",
           "hdb", "bhdstudio", "cinephiles", "wildcat", "hone", "d-zer0", "byndr"}
LOW_QUALITY = {"yts", "yify", "rarbg", "tigole", "hevcbay", "psa", "x0r", "evo"}


def score_release(release: dict, preset: str = "4k_compact",
                  prefer_hdr: bool = True) -> dict:
    """Accept an Arr release object with byte size and optional seed count."""
    if not isinstance(preset, str) or preset not in PRESETS:
        raise ValueError("Unknown release preset")
    if not isinstance(release, dict) or not isinstance(prefer_hdr, bool):
        raise ValueError("Expected a release object and a Boolean HDR preference")
    target, minimum, maximum = PRESETS[preset]
    raw_title = str(release.get("title") or "").rstrip()
    title = re.sub(r"\.(?:mkv|mp4|m4v|avi|ts|webm)$", "", raw_title, flags=re.I)
    release_name = title.replace("_", ".")
    # Start at the technical suffix when it can be located. A title such as
    # Cam (2018) or R5 (2020) should not be classified as a capture.
    release_marker = re.search(r"\b(?:19\d{2}|20\d{2}|S\d{2}(?:E\d{2})*)\b", release_name, re.I)
    suffix = release_name[release_marker.end():] if release_marker else ""
    tags = suffix if suffix.strip(". -[]()") else release_name
    junk = JUNK.search(tags)
    raw_seeds = release.get("seeders")
    seeds = int(raw_seeds) if raw_seeds is not None else None
    torrent = str(release.get("protocol") or "torrent").casefold() == "torrent"
    reasons = []
    blocked = []
    if not title:
        blocked.append("Missing release title")
    if junk:
        blocked.append(junk[0].upper())
    if torrent and seeds is not None and seeds <= 0:
        blocked.append("No seeders")

    match = re.search(r"\b(2160p|1080[pi]|720p|480p|4K|UHD)\b", tags, re.I)
    resolution = (2160 if match[0].lower() in ("4k", "uhd") else int(match[0][:-1])) if match else 0
    points = 45 if resolution == target else 10 if resolution == 1080 else 0
    if preset == "1080p" and resolution > target:
        points -= 28
    source, source_points = next(((name, points) for name, pattern, points in SOURCE
                                  if re.search(pattern, tags, re.I)), ("Unknown", 0))
    hdr, hdr_points = next(((name, points) for name, pattern, points in HDR
                            if re.search(pattern, tags, re.I)), ("SDR", 0))
    audio, audio_points = next(((name, points) for name, pattern, points in AUDIO
                                if re.search(pattern, tags, re.I)), (None, 0))
    points += source_points + (hdr_points if prefer_hdr else -hdr_points) + audio_points
    origin = ORIGIN.search(tags) if source.startswith("WEB") else None
    if origin:
        points += {"ATVP": 6, "MA": 5, "AMZN": 4, "DSNP": 3, "NF": 3}[origin[0].upper()]
    group = str(release.get("releaseGroup") or "").casefold()
    if not group:
        suffix = re.search(r"-([\w.]+(?:-[\w.]+)?)\b(?:\s*\[[^\]]*\])?$", tags)
        if suffix:
            group = suffix[1].casefold()
            if group not in TRUSTED | LOW_QUALITY:
                group = group.rsplit("-", 1)[-1]
    if group in TRUSTED:
        points += 9
        reasons.append("Trusted release group")
    if group.startswith(("yts.", "yify.")) or group in LOW_QUALITY:
        points -= 18
        reasons.append("Low-quality or compressed re-encode group")
    if re.search(r"\b(?:REPACK\d*|PROPER)\b", tags, re.I):
        points += 5
        reasons.append("Repack or proper")
    if torrent and seeds is not None and seeds > 0:
        points += min(16, round(math.log2(seeds + 1) * 2))
    size = float(release.get("size") or 0) / 10**9
    if not math.isfinite(size) or size < 0:
        raise ValueError("Release size must be finite and nonnegative")
    if minimum <= size <= maximum:
        points += 15
    elif size:
        points -= min(45, 14 + round(2 * abs(size - min(max(size, minimum), maximum))))
        reasons.append("Outside preset size range")
    if preset == "4k_compact" and source == "Remux":
        points -= 12
    return {"title": title, "preset": preset, "score": points, "blocked": bool(blocked),
            "blockReasons": blocked, "reasons": reasons, "resolution": resolution,
            "source": source, "hdr": hdr, "audio": audio, "origin": origin[0].upper() if origin else None,
            "group": group or None, "seeders": seeds, "sizeGB": round(size, 2)}
