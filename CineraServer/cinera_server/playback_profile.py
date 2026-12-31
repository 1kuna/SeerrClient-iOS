"""Policy for client playback negotiation and external subtitles."""

from __future__ import annotations


def select_subtitle(tracks: list[dict], language: str = "en") -> dict | None:
    aliases = {"en", "eng", "english"} if language.lower() in ("en", "eng", "english") else {language.lower()}
    matches = [track for track in tracks
               if str(track.get("language") or track.get("Language") or "").lower() in aliases]
    if not matches:
        return None

    def priority(track: dict) -> tuple:
        codec = str(track.get("codec") or track.get("Codec") or "").lower()
        return (bool(track.get("external") or track.get("IsExternal")),
                codec != "mov_text", bool(track.get("default") or track.get("IsDefault")))

    return max(matches, key=priority)


def plan_playback(media: dict, device: dict, hdr: str = "auto",
                  subtitles: list[dict] | None = None) -> dict:
    if hdr not in ("auto", "on", "off"):
        raise ValueError("Unknown HDR preference")
    source_hdr = str(media.get("hdr") or "sdr").lower() not in ("sdr", "false", "none")
    supports_hdr = device.get("supportsHdr")
    hdr_enabled = supports_hdr is not False and (hdr == "on" or (hdr == "auto" and bool(supports_hdr)))
    tone_map = source_hdr and not hdr_enabled
    direct = bool(device.get("supportsDirectPlay", True)) and not tone_map
    return {"mode": "direct_play" if direct else "transcode", "hdr": hdr,
            "outputHdr": source_hdr and hdr_enabled, "toneMap": tone_map,
            "subtitle": select_subtitle(subtitles or [], device.get("subtitleLanguage", "en"))}
