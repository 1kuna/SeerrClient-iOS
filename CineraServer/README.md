# Cinera Server

From the repository root, run one command to start the stack with Docker Compose.

```sh
(cd CineraServer/deploy && docker compose up -d --build)
```

Open Jellyfin at `http://localhost:8096` and complete its setup. Use the
Jellyfin session token as `Authorization: Bearer <token>` on Cinera requests
at `http://localhost:8097`. Start with `GET /health` for a check without
authentication. Compose publishes the interfaces on loopback by default.
Set `CINERA_BIND` to the host interface you intend clients to use.

### First-time configuration

1. Copy `CineraServer/deploy/.env.example` to `CineraServer/deploy/.env`.
   Set the download and library managers' API keys as you configure their apps.
   Set `PUID` and `PGID` to the host user that owns the data directory. Create
   `data/torrents`, `data/media/movies`, and `data/media/tv` under
   `CineraServer/deploy/` or under your configured `MEDIA_PATH`. Give that
   user write access and Jellyfin read access.
2. Use `/data/torrents` for qBittorrent downloads, `/data/media/movies` for
   Radarr, and `/data/media/tv` for Sonarr. Use the same library paths in
   Jellyfin and Bazarr. Connect Radarr and Sonarr to qBittorrent at
   `qbittorrent:8080` and add your indexers in Prowlarr. The local setup UIs
   are on ports 7878, 8989, 9696, 6767, and 8080.
3. Fill in `QBIT_USER` and `QBIT_PASS` for PlayNow, and set
   `JELLYFIN_API_KEY` to let PlayNow request library refreshes after downloads.
   `TMDB_API_KEY` enables title matching and related recommendations.
   `BAZARR_API_KEY` enables the subtitle status check.
   Optional `SEERR_URL` and `SEERR_API_KEY` keep Seerr deletion sync working.
   Run the start command again after changing `.env`. Recyclarr syncs the
   TRaSH profiles on its schedule once the Radarr and Sonarr keys are set.

To route qBittorrent through Gluetun, configure the VPN variables in `.env`
and use the VPN override. Set the qBittorrent host in Radarr and Sonarr to
`gluetun:8080`.

```sh
(cd CineraServer/deploy && docker compose -f docker-compose.yml \
  -f docker-compose.vpn.yml --profile vpn up -d --build)
```

Back up `cinera.db` using SQLite's online backup or stop Cinera and back up
the `cinera` volume. To migrate from PlayNow, copy `watch_history.jsonl` and
`playnow_progress.json` into that volume before starting Cinera. A standalone
process can use `CINERA_DB_PATH`, `WATCH_HISTORY_PATH` and
`PLAYNOW_PROGRESS_PATH` to point at local files. Cinera retains the source
files and imports each once.

### API examples

Paths below accept a Jellyfin token. Pass a JSON body unless noted.

| Endpoint | Request |
| --- | --- |
| `GET /api/server/info` | Server version and supported import providers and presets |
| `GET /api/recommendations` | Optional repeated `inLibrary=movie-123` or `inLibrary=tv-456` alongside server exclusions |
| `POST /api/import/netflix`, `/letterboxd` | CSV body with `Content-Type: text/csv`, or JSON with a `content` string |
| `POST /api/import/trakt`, `/simkl` | JSON list or object containing movie and show histories |
| `GET /api/import/runs` | Import counts for each run |
| `POST /api/releases/score` | `preset`, `preferHdr`, and `releases` with `title`, `size` in bytes, and `seeders` |
| `POST /api/download/smart` | `mediaType` and an existing Arr `movieId` or `episodeId`. For movies, `tmdbId` may identify an existing Radarr entry. Optional `preset` and `preferHdr`. |
| `GET /api/preferences/device?deviceId=tv` | Read the device preference |
| `POST /api/preferences/device` | `deviceId`, plus `hdr` set to `auto`, `on`, or `off` |
| `POST /api/playback/plan` | `deviceId`, `media` with `hdr`, `device` capabilities `supportsHdr` and `supportsDirectPlay`, and optional `subtitles` |
| `GET /api/subtitles/status` | Bazarr availability |

Smart download tries ranked, eligible releases and reports when no candidate
can be safely grabbed. A transport failure terminates the request so an
ambiguous grab does not enqueue a second download.

The legacy PlayNow routes are available on the same port. Watch history and
recommendations are shared across clients on this server, matching the
original PlayNow history model. On deletion, Cinera saves the Jellyfin
watch state before removing files. Torrent cleanup compares the release title
with the requested title to avoid deleting similarly named downloads.

```sh
myce run --wait -- python3 -m unittest discover -s CineraServer/tests -v
```

Release categories and the Recyclarr profile IDs come from
[TRaSH Guides](https://trash-guides.info/) and
[Recyclarr's templates](https://github.com/recyclarr/config-templates).
