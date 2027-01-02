# Cinera — Decisions

- **2026-12-29 — Product name & direction:** Rebrand across all platforms as **Cinera**. Clean, native, purpose-made experience (hide upstream stack names like Seerr, Jellyfin, Radarr, Sonarr, qBittorrent; single sign-in).
- **2026-12-30 — Netflix / Apple TV-grade architecture ("Cinera Server"):**
  - Build a unified **Cinera Server** gateway in front of Jellyfin, Radarr, Sonarr, Prowlarr, qBittorrent, and Bazarr (one `docker-compose.yml`, single login, eventually dropping Seerr) so anyone can self-host it cleanly.
  - Zero resolution/HDR/Dolby pickers while browsing — tapping a title starts downloading immediately using automatic TRaSH-based torrent quality heuristics and a simple quality preset in Settings, plus a per-device HDR (`Auto`/`On`/`Off`) playback toggle.
  - Permanent watch history in Cinera Server (survives library deletions), **Mark as Watched**, scrobble/history import (Trakt, Simkl, Letterboxd, Netflix CSV), and smart recommendations.
  - Full visual rebrand: remove purple, custom Cinera logo/icon, Apple Liquid Glass monochrome vs. cinema amber accent to be selected after reviewing logo concepts.
- **2026-12-31 — Ratings and recommendations:** Use Netflix-style tiers **Not for me**, **Liked it**, and **Loved it**. Score taste using directors, writers/showrunners, cast, studios/networks, micro-genre keywords, and implicit abandonment, rewatch, and binge signals. Find candidates through related titles, filmographies, taste-matched discovery, and trending. Cap franchises within each shelf and give every recommendation a short reason. Keep Watchlist out of taste scoring. Zach uses it for titles he should watch someday, which do not reflect his mood or taste.
- **2027-01-02 — TestFlight builds:** "you never need to ask my permission to push the testflight builds" — push verified Apple (iOS, tvOS, macOS) builds directly to TestFlight without waiting for approval.
