// src/App.jsx
// Kuna Seerr for Windows — Discover, Library, Search, Live Downloads, Settings
// Full parity with iOS/iPadOS/tvOS + cross-device Jellyfin watch progress sync.

import React, { useEffect, useState, useCallback, useRef } from 'react';
import {
  Film, PlaySquare, Search, ArrowDownCircle, Settings, Bookmark, AlertTriangle,
  Minus, Square, X, Wifi, Globe, Play, LogOut, Tv, Trash2
} from 'lucide-react';
import VideoPlayerModal from './components/VideoPlayerModal.jsx';
import RequestModal from './components/RequestModal.jsx';

function formatBytes(b) {
  if (!b || b <= 0) return '0 MB';
  const gb = b / 1e9;
  return gb >= 1 ? `${gb.toFixed(2)} GB` : `${(b / 1e6).toFixed(0)} MB`;
}

function formatSpeed(bps) {
  if (!bps || bps < 1024) return null;
  const mb = bps / 1048576;
  return mb >= 1 ? `${mb.toFixed(1)} MB/s` : `${Math.round(bps / 1024)} KB/s`;
}

function formatETA(sec) {
  if (!sec || !Number.isFinite(sec) || sec <= 0 || sec > 8640000) return null;
  const total = Math.round(sec);
  if (total < 60) return `${total}s left`;
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  return h > 0 ? `${h}h ${m}m left` : `${m}m left`;
}

function cleanDownloadTitle(raw) {
  if (!raw) return 'Downloading…';
  const cleaned = raw
    .replace(/\[[^\]]*\]/g, ' ')
    .replace(/[._]+/g, ' ')
    .replace(/\b((19|20)\d{2}\b.*|director'?s?\s*cut\b.*|extended(\s+edition|\s+cut)?\b.*|unrated\b.*|theatrical\b.*|special\s+edition\b.*|remastered\b.*|repack\b.*|proper\b.*|2160p\b.*|1080p\b.*|720p\b.*|480p\b.*|4K\b.*|UHD\b.*|WEB[- ]?DL\b.*|WEBRip\b.*|Blu[- ]?Ray\b.*|BDRip\b.*|REMUX\b.*|HDR10?\+?\b.*|DV\b.*|DoVi\b.*|HEVC\b.*|x265\b.*|x264\b.*|H\s?265\b.*|H\s?264\b.*|10bit\b.*|AAC\b.*|DDP?\s?5\s?1\b.*|5\s+1\b.*|Atmos\b.*|TrueHD\b.*|YTS\b.*|YIFY\b.*|RARBG\b.*)/gi, '')
    .replace(/\(\s*\)/g, '')
    .replace(/-\s*[A-Za-z0-9]+$/g, '')
    .replace(/\s+/g, ' ')
    .replace(/[-–—:(]+$/, '')
    .trim();
  return cleaned || raw;
}

function seerrHttpStatus(err) {
  const m = (err?.message || '').match(/(?:^|: Error: )Seerr HTTP (\d+):/);
  return m ? Number(m[1]) : null;
}

export default function App() {
  const [cfg, setCfg] = useState(null);
  const [tab, setTab] = useState('discover');
  const [signedIn, setSignedIn] = useState(false);

  // Sign-in form
  const [loginForm, setLoginForm] = useState({
    localSeerrURL: 'http://192.168.0.64:5055',
    remoteSeerrURL: 'https://z-home-media.tail82cb7a.ts.net',
    localJellyfinURL: 'http://192.168.0.64:8096',
    remoteJellyfinURL: 'https://z-home-media.tail82cb7a.ts.net:8443',
    username: 'kuna',
    password: '',
  });
  const [loginBusy, setLoginBusy] = useState(false);
  const [loginErr, setLoginErr] = useState('');

  // Data
  const [trending, setTrending] = useState([]);
  const [popMovies, setPopMovies] = useState([]);
  const [popTV, setPopTV] = useState([]);
  const [movieProfiles, setMovieProfiles] = useState([]);
  const [tvProfiles, setTvProfiles] = useState([]);
  const [continueWatching, setContinueWatching] = useState([]);
  const [libMovies, setLibMovies] = useState([]);
  const [libShows, setLibShows] = useState([]);
  const [libFilter, setLibFilter] = useState('all');
  const [activeDownloads, setActiveDownloads] = useState([]);
  const [queuedRequests, setQueuedRequests] = useState([]);
  const [movingRequestIds, setMovingRequestIds] = useState(() => new Set());
  const [watchlist, setWatchlist] = useState([]);
  const [toast, setToast] = useState(null);
  const notifiedStuckRef = useRef(new Set());
  const seenDownloadingRef = useRef(new Set());
  const [playNowProgress, setPlayNowProgress] = useState({});
  const playNowProgressRef = useRef({});
  const [nextEpisode, setNextEpisode] = useState(null);
  const libraryLoadedRef = useRef(false);
  const libraryRef = useRef({ movies: [], shows: [] });
  const tmdbCacheRef = useRef(new Map());
  const [searchQuery, setSearchQuery] = useState('');
  const [searchResults, setSearchResults] = useState([]);
  const [showLoginAdvanced, setShowLoginAdvanced] = useState(false);
  const [showSettingsAdvanced, setShowSettingsAdvanced] = useState(false);
  const [heroIdx, setHeroIdx] = useState(0);

  // Modals
  const [selectedSeerrItem, setSelectedSeerrItem] = useState(null);
  const [playingItem, setPlayingItem] = useState(null);
  const [selectedSeries, setSelectedSeries] = useState(null);
  const [seriesEpisodes, setSeriesEpisodes] = useState([]);
  const [confirmDeleteItem, setConfirmDeleteItem] = useState(null);
  const [deletingLibraryItem, setDeletingLibraryItem] = useState(false);
  const [handoffRemote, setHandoffRemote] = useState(null);
  const [handoffWarmURL, setHandoffWarmURL] = useState(null);
  const prewarmMapRef = useRef(new Map());
  const hoverTimerRef = useRef(null);

  // Load persisted config on launch
  useEffect(() => {
    window.kunaAPI.state.get().then((s) => {
      setCfg(s);
      setLoginForm((prev) => ({
        ...prev,
        localSeerrURL: s.localSeerrURL || prev.localSeerrURL,
        remoteSeerrURL: s.remoteSeerrURL || prev.remoteSeerrURL,
        localJellyfinURL: s.localJellyfinURL || prev.localJellyfinURL,
        remoteJellyfinURL: s.remoteJellyfinURL || prev.remoteJellyfinURL,
        username: s.username || prev.username,
      }));
      if (s.seerrCookie && s.jellyfinToken) {
        setSignedIn(true);
      }
    });
  }, []);

  const prewarmItem = useCallback((item) => {
    if (!item?.Id || item.Type === 'Series') return;
    const cached = prewarmMapRef.current.get(item.Id);
    if (cached && Date.now() - cached.ts < 90000) return;
    const mediaSourceId = item.MediaSources?.[0]?.Id || item.Id;
    prewarmMapRef.current.set(item.Id, { resolved: null, ts: Date.now() });
    window.kunaAPI.resolvePlayback({ itemId: item.Id, mediaSourceId })
      .then((resolved) => {
        prewarmMapRef.current.set(item.Id, { resolved, ts: Date.now() });
        if (resolved && !resolved.isHLS && resolved.streamURL) {
          window.kunaAPI.prefetchHeader?.(resolved.streamURL).catch(() => {});
        }
      })
      .catch(() => { prewarmMapRef.current.delete(item.Id); });
  }, []);

  const scheduleHoverPrewarm = useCallback((item) => {
    if (hoverTimerRef.current) clearTimeout(hoverTimerRef.current);
    hoverTimerRef.current = setTimeout(() => prewarmItem(item), 160);
  }, [prewarmItem]);

  const refreshLibrary = useCallback(async (userIdOverride) => {
    const uid = userIdOverride || cfg?.jellyfinUserId;
    if (!uid) return;
    const fields = 'Overview,MediaSources,ProviderIds,UserData';
    const [cw, mv, tv] = await Promise.all([
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items/Resume?Limit=12&Recursive=true&MediaTypes=Video&Fields=${fields}` }).catch(() => ({ Items: [] })),
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items?IncludeItemTypes=Movie&Recursive=true&SortBy=DateCreated,SortName&SortOrder=Descending&Fields=${fields}` }).catch(() => ({ Items: [] })),
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items?IncludeItemTypes=Series&Recursive=true&SortBy=DateCreated,SortName&SortOrder=Descending&Fields=${fields}` }).catch(() => ({ Items: [] })),
    ]);
    const movies = mv.Items || [];
    const shows = tv.Items || [];
    libraryRef.current = { movies, shows };
    setContinueWatching(cw.Items || []);
    setLibMovies(movies);
    setLibShows(shows);
    libraryLoadedRef.current = true;
    // Silently pre-warm top Continue Watching item so clicking it opens near-instantly
    if (cw.Items?.[0]?.Id) {
      prewarmItem(cw.Items[0]);
    }
  }, [cfg?.jellyfinUserId, prewarmItem]);

  const refreshDiscover = useCallback(async () => {
    const [tr, mv, tv] = await Promise.all([
      window.kunaAPI.seerr({ path: '/api/v1/discover/trending?page=1' }).catch(() => ({ results: [] })),
      window.kunaAPI.seerr({ path: '/api/v1/discover/movies?page=1' }).catch(() => ({ results: [] })),
      window.kunaAPI.seerr({ path: '/api/v1/discover/tv?page=1' }).catch(() => ({ results: [] })),
    ]);
    setTrending(tr.results || []);
    setPopMovies(mv.results || []);
    setPopTV(tv.results || []);

    // Profiles
    for (const [svc, setter] of [['radarr', setMovieProfiles], ['sonarr', setTvProfiles]]) {
      window.kunaAPI.seerr({ path: `/api/v1/service/${svc}` })
        .then((servers) => {
          const def = servers.find((s) => s.isDefault) || servers[0];
          if (!def) return;
          return window.kunaAPI.seerr({ path: `/api/v1/service/${svc}/${def.id}` });
        })
        .then((det) => { if (det?.profiles) setter(det.profiles); })
        .catch(() => {});
    }
  }, []);

  const refreshWatchlist = useCallback(async () => {
    try {
      const first = await window.kunaAPI.seerr({ path: '/api/v1/discover/watchlist?page=1' });
      const totalPages = Math.max(1, first?.totalPages || 1);
      const rawRows = [...(first?.results || [])];
      for (let page = 2; page <= totalPages; page++) {
        const next = await window.kunaAPI.seerr({ path: `/api/v1/discover/watchlist?page=${page}` });
        rawRows.push(...(next?.results || []));
      }
      const seen = new Set();
      const rows = rawRows.filter((row) => {
        const kind = row.mediaType === 'tv' ? 'tv' : 'movie';
        const key = `${kind}-${row.tmdbId}`;
        if (seen.has(key)) return false;
        seen.add(key);
        return true;
      });
      const hydrated = await Promise.all(
        rows.map(async (row) => {
          const kind = row.mediaType === 'tv' ? 'tv' : 'movie';
          const cacheKey = `${kind}-${row.tmdbId}`;
          try {
            let det = tmdbCacheRef.current.get(cacheKey);
            if (!det) {
              det = await window.kunaAPI.seerr({ path: `/api/v1/${kind}/${row.tmdbId}` });
              tmdbCacheRef.current.set(cacheKey, det);
            }
            return { ...det, id: row.tmdbId, mediaType: kind };
          } catch (_) {
            return { id: row.tmdbId, mediaType: kind, title: kind === 'movie' ? row.title : undefined, name: kind === 'tv' ? row.title : undefined };
          }
        })
      );
      setWatchlist(hydrated);
    } catch (_) {}
  }, []);

  const isInWatchlist = useCallback((item) => {
    const kind = item.mediaType === 'tv' || (!item.title && !!item.name) ? 'tv' : 'movie';
    return watchlist.some((w) => w.id === item.id && (w.mediaType === 'tv' || (!w.title && !!w.name)) === (kind === 'tv'));
  }, [watchlist]);

  const toggleWatchlist = useCallback(async (item) => {
    const kind = item.mediaType === 'tv' || (!item.title && !!item.name) ? 'tv' : 'movie';
    if (isInWatchlist(item)) {
      try {
        await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/watchlist/${item.id}?mediaType=${kind}` });
      } catch (err) {
        if (seerrHttpStatus(err) !== 404) return;
      }
      setWatchlist((prev) => prev.filter((w) => !(w.id === item.id && (w.mediaType === 'tv' || (!w.title && !!w.name)) === (kind === 'tv'))));
    } else {
      try {
        await window.kunaAPI.seerr({
          method: 'POST',
          path: '/api/v1/watchlist',
          body: { tmdbId: item.id, mediaType: kind, title: item.title || item.name || '' },
        });
      } catch (err) {
        if (seerrHttpStatus(err) !== 409) return;
      }
      setWatchlist((prev) => [{ ...item, mediaType: kind }, ...prev.filter((w) => !(w.id === item.id && (w.mediaType === 'tv' || (!w.title && !!w.name)) === (kind === 'tv')))]);
    }
  }, [isInWatchlist]);

  const refreshDownloads = useCallback(async () => {
    try {
      const [reqs, torrents, pnRes] = await Promise.all([
        window.kunaAPI.seerr({ path: '/api/v1/request?take=200&skip=0&filter=all' }).catch(() => ({ results: [] })),
        window.kunaAPI.qbitTorrents().catch(() => []),
        window.kunaAPI.playNowStatus().catch(() => ({ items: [] })),
      ]);
      const pnItems = pnRes?.items || [];
      const completedNames = pnRes?.completedNames || [];
      const completedTmdbSet = new Set(pnRes?.completedTmdbIds || []);
      const pnProg = pnRes?.playNowProgress || {};
      playNowProgressRef.current = pnProg;
      setPlayNowProgress(pnProg);
      const knownInLibrary = new Set([
        ...libraryRef.current.movies.map((m) => `movie-${m.ProviderIds?.Tmdb || m.ProviderIds?.tmdb || ''}`),
        ...libraryRef.current.shows.map((s) => `tv-${s.ProviderIds?.Tmdb || s.ProviderIds?.tmdb || ''}`),
      ]);
      const seen = new Set();
      const items = [];
      const queued = [];
      for (const r of reqs.results || []) {
        const dls = [...(r.media?.downloadStatus || []), ...(r.media?.downloadStatus4k || [])];
        const kind = r.type === 'tv' ? 'tv' : 'movie';
        const tmdbKey = `${kind}-${r.media?.tmdbId || ''}`;
        if (dls.length > 0) {
          seenDownloadingRef.current.add(r.id);
          if (r.media?.tmdbId) seenDownloadingRef.current.add(tmdbKey);
        }
        if (dls.length === 0 && r.status === 2 && (r.media?.status === 2 || r.media?.status === 3)) {
          if (
            knownInLibrary.has(tmdbKey) ||
            completedTmdbSet.has(tmdbKey) ||
            seenDownloadingRef.current.has(r.id) ||
            seenDownloadingRef.current.has(tmdbKey)
          ) {
            continue;
          }
          queued.push(r);
          continue;
        }
        for (const d of dls) {
          const key = `${d.externalId || 0}-${d.title || ''}`;
          if (seen.has(key)) continue;
          seen.add(key);
          const qMatch = torrents.find((t) => (t.name || '').toLowerCase() === (d.title || '').toLowerCase());
          const pnMatch = pnItems.find((p) => (p.name || '').toLowerCase() === (d.title || '').toLowerCase())
            || pnItems.find((p) => p.size && d.size && Math.abs(p.size - d.size) / d.size < 0.02);
          const size = pnMatch?.size || qMatch?.size || d.size || 0;
          const progress = pnMatch?.progress ?? qMatch?.progress ?? (size > 0 ? Math.max(0, (size - (d.sizeLeft ?? size)) / size) : 0);
          const isSeedingOrDone = progress >= 0.999 || /UP$/i.test(qMatch?.state || pnMatch?.state || '');
          const tmdbId = r.media?.tmdbId || null;
          let det = tmdbId ? tmdbCacheRef.current.get(`${kind}-${tmdbId}`) : null;
          if (!det && tmdbId) {
            det = await window.kunaAPI.seerr({ path: `/api/v1/${kind}/${tmdbId}` }).catch(() => null);
            if (det) tmdbCacheRef.current.set(`${kind}-${tmdbId}`, det);
          }
          items.push({
            id: key,
            tmdbId,
            mediaType: kind,
            title: det?.title || det?.name || pnMatch?.displayTitle || cleanDownloadTitle(d.title),
            posterPath: det?.posterPath || null,
            backdropPath: det?.backdropPath || null,
            year: (det?.releaseDate || det?.firstAirDate || '').slice(0, 4),
            progress,
            size,
            downloaded: size * progress,
            speed: isSeedingOrDone ? null : (pnMatch?.dlspeed || qMatch?.dlspeed || null),
            eta: isSeedingOrDone ? null : (pnMatch?.eta || qMatch?.eta || null),
            timeLeft: isSeedingOrDone ? 'Finishing up…' : d.timeLeft,
            playNow: pnMatch || null,
          });
        }
      }
      // Surface brand-new PlayNow downloads immediately before Seerr's 60s Radarr/Sonarr sync catches up
      const matchedHashes = new Set(items.map((it) => it.playNow?.hash).filter(Boolean));
      for (const pn of pnItems) {
        if (!pn.hash || matchedHashes.has(pn.hash)) continue;
        const size = pn.size || 0;
        const progress = pn.progress || 0;
        const isDone = progress >= 0.999 || /UP$/i.test(pn.state || '');
        items.push({
          id: `pn-${pn.hash}`,
          tmdbId: null,
          mediaType: 'movie',
          title: pn.displayTitle || cleanDownloadTitle(pn.name),
          posterPath: null,
          backdropPath: null,
          year: '',
          progress,
          size,
          downloaded: size * progress,
          speed: isDone ? null : (pn.dlspeed || null),
          eta: isDone ? null : (pn.eta || null),
          timeLeft: isDone ? 'Finishing up…' : null,
          playNow: pn,
        });
      }
      setActiveDownloads(items);
      const hydratedQueued = await Promise.all(
        queued.map(async (r) => {
          const kind = r.type === 'tv' ? 'tv' : 'movie';
          const tmdbId = r.media?.tmdbId;
          const ageSec = r.createdAt ? (Date.now() - Date.parse(r.createdAt)) / 1000 : 0;
          try {
            const cacheKey = `${kind}-${tmdbId}`;
            let det = tmdbCacheRef.current.get(cacheKey);
            if (!det) {
              det = await window.kunaAPI.seerr({ path: `/api/v1/${kind}/${tmdbId}` });
              tmdbCacheRef.current.set(cacheKey, det);
            }
            let noDigitalRelease = false;
            if (kind === 'movie') {
              const now = Date.now();
              const rels = det.releases?.results || [];
              let hasDigital = false;
              for (const c of rels) {
                for (const rd of c.release_dates || []) {
                  if ((rd.type === 4 || rd.type === 5) && rd.release_date && Date.parse(rd.release_date) <= now) {
                    hasDigital = true;
                    break;
                  }
                }
                if (hasDigital) break;
              }
              const relAgeDays = det.releaseDate ? (now - Date.parse(det.releaseDate)) / 86400000 : -1;
              noDigitalRelease = !hasDigital && relAgeDays < 90;
            }
            return {
              id: r.id,
              mediaId: r.media?.id || null,
              tmdbId,
              mediaType: kind,
              title: det.title || det.name || `Request #${r.id}`,
              posterPath: det.posterPath,
              releaseDate: det.releaseDate || det.firstAirDate,
              noDigitalRelease,
              isStuck: noDigitalRelease ? ageSec >= 30 : ageSec >= 120,
              hydrated: true,
              createdAt: r.createdAt,
            };
          } catch (_) {
            return { id: r.id, tmdbId, mediaType: kind, title: `Request #${r.id}`, isStuck: false, hydrated: false, createdAt: r.createdAt };
          }
        })
      );
      // Skip any queued request whose title already matches an active or completed torrent/download
      const normWords = (s) => (s || '')
        .toLowerCase()
        .replace(/&/g, ' ')
        .replace(/[^a-z0-9]+/g, ' ')
        .trim()
        .split(/\s+/)
        .filter((w) => w && w !== 'and' && w !== 'the');
      const allKnownDownloadTexts = [
        ...items.map((it) => normWords(it.title).join(' ')),
        ...torrents.map((t) => normWords(t.name).join(' ')),
        ...pnItems.map((p) => normWords(p.name).join(' ')),
        ...completedNames.map((n) => normWords(n).join(' ')),
      ].filter(Boolean);

      const trulyQueued = hydratedQueued.filter((q) => {
        const words = normWords(q.title);
        if (words.length === 0) return true;
        const needle = words.join(' ');
        const matched = allKnownDownloadTexts.some((hay) => hay.includes(needle) || words.every((w) => hay.includes(w)));
        return !matched;
      });
      setQueuedRequests(trulyQueued);

      // Auto-dismiss a "Download didn't start" toast as soon as that request starts downloading or finishes
      const queuedIdSet = new Set(trulyQueued.map((q) => q.id));
      setToast((prev) => (prev?.request?.id && !queuedIdSet.has(prev.request.id) ? null : prev));

      if (libraryLoadedRef.current) {
        for (const q of trulyQueued) {
          const ageSec = q.createdAt ? (Date.now() - Date.parse(q.createdAt)) / 1000 : 0;
          if (q.isStuck && q.hydrated && ageSec < 1800 && !notifiedStuckRef.current.has(q.id)) {
            notifiedStuckRef.current.add(q.id);
            const reason = q.noDigitalRelease
              ? `${q.title} is still in theaters (no digital release yet — theater recordings are blocked).`
              : `No good 4K or 1080p copy found for ${q.title} yet.`;
            setToast({ title: `Download didn't start: ${q.title}`, body: reason, request: q });
            try {
              if (typeof Notification !== 'undefined') {
                new Notification(`Download didn't start: ${q.title}`, { body: reason });
              }
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }, []);

  const moveQueuedToWatchlist = useCallback(async (q) => {
    if (!q?.tmdbId || movingRequestIds.has(q.id)) return false;
    setMovingRequestIds((prev) => new Set(prev).add(q.id));
    try {
      try {
        await window.kunaAPI.seerr({
          method: 'POST',
          path: '/api/v1/watchlist',
          body: { tmdbId: q.tmdbId, mediaType: q.mediaType, title: q.title },
        });
      } catch (err) {
        if (seerrHttpStatus(err) !== 409) {
          return false;
        }
      }
      await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/request/${q.id}` }).catch(() => {});
      if (q.mediaId) {
        await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/media/${q.mediaId}` }).catch(() => {});
      }
      refreshWatchlist();
      refreshDownloads();
      return true;
    } finally {
      setMovingRequestIds((prev) => {
        const next = new Set(prev);
        next.delete(q.id);
        return next;
      });
    }
  }, [movingRequestIds, refreshWatchlist, refreshDownloads]);

  useEffect(() => {
    if (!signedIn || !cfg) return;
    refreshDiscover();
    refreshLibrary(cfg.jellyfinUserId);
    refreshDownloads();
  }, [signedIn, cfg?.jellyfinUserId, refreshDiscover, refreshLibrary, refreshDownloads]);

  // Live download polling (every 4s while active, 15s idle) + automatic Library & Discover sync
  useEffect(() => {
    if (!signedIn) return;
    const ms = activeDownloads.length > 0 ? 4000 : 15000;
    const t = setInterval(refreshDownloads, ms);
    return () => clearInterval(t);
  }, [signedIn, activeDownloads.length, refreshDownloads]);

  useEffect(() => {
    if (!signedIn || !cfg?.jellyfinUserId) return;
    refreshWatchlist();
    const libTimer = setInterval(() => refreshLibrary(cfg.jellyfinUserId), 20000);
    const discTimer = setInterval(refreshDiscover, 60000);
    const wlTimer = setInterval(refreshWatchlist, 30000);
    const onFocus = () => {
      refreshLibrary(cfg.jellyfinUserId);
      refreshDownloads();
      refreshWatchlist();
    };
    window.addEventListener('focus', onFocus);
    return () => {
      clearInterval(libTimer);
      clearInterval(discTimer);
      clearInterval(wlTimer);
      window.removeEventListener('focus', onFocus);
    };
  }, [signedIn, cfg?.jellyfinUserId, refreshLibrary, refreshDiscover, refreshDownloads, refreshWatchlist]);

  // Live Handoff polling (2.5s when idle) + silent Direct Play pre-warm for <250ms Switch Here
  useEffect(() => {
    if (!signedIn || playingItem) {
      setHandoffRemote(null);
      setHandoffWarmURL(null);
      return;
    }
    let alive = true;
    const poll = async () => {
      try {
        const res = await window.kunaAPI.handoff.current();
        if (!alive) return;
        const active = res?.active || null;
        setHandoffRemote(active);
        if (!active?.itemId) {
          setHandoffWarmURL(null);
          return;
        }
        const existing = prewarmMapRef.current.get(active.itemId);
        if (!existing || Date.now() - existing.ts > 90000) {
          prewarmMapRef.current.set(active.itemId, { resolved: null, ts: Date.now() });
          window.kunaAPI.resolvePlayback({
            itemId: active.itemId,
            mediaSourceId: active.mediaSourceId || active.itemId,
          }).then((resolved) => {
            if (!alive) return;
            prewarmMapRef.current.set(active.itemId, { resolved, ts: Date.now() });
            if (resolved && !resolved.isHLS && resolved.streamURL) {
              const pos = Math.max(0, Math.floor(active.positionSeconds || 0));
              setHandoffWarmURL(`${resolved.streamURL}#t=${pos}`);
            }
          }).catch(() => {});
        } else if (existing.resolved && !existing.resolved.isHLS && existing.resolved.streamURL && !handoffWarmURL) {
          const pos = Math.max(0, Math.floor(active.positionSeconds || 0));
          setHandoffWarmURL(`${existing.resolved.streamURL}#t=${pos}`);
        }
      } catch (_) {}
    };
    poll();
    const t = setInterval(poll, 2500);
    return () => { alive = false; clearInterval(t); };
  }, [signedIn, playingItem]);

  // Search debounce
  useEffect(() => {
    if (!signedIn || !searchQuery.trim()) {
      setSearchResults([]);
      return;
    }
    const t = setTimeout(() => {
      window.kunaAPI.seerr({ path: `/api/v1/search?query=${encodeURIComponent(searchQuery.trim())}&page=1` })
        .then((d) => setSearchResults(d.results || []))
        .catch(() => {});
    }, 280);
    return () => clearTimeout(t);
  }, [searchQuery, signedIn]);

  async function handleSignIn(e) {
    e.preventDefault();
    setLoginBusy(true);
    setLoginErr('');
    try {
      const next = await window.kunaAPI.auth.signIn(loginForm);
      setCfg(next);
      setSignedIn(true);
      setLoginForm((prev) => ({ ...prev, password: '' }));
    } catch (err) {
      setLoginErr(err.message || 'Sign-in failed');
    } finally {
      setLoginBusy(false);
    }
  }

  async function handleSignOut() {
    await window.kunaAPI.auth.signOut();
    setSignedIn(false);
  }

  async function openSeries(series) {
    setSelectedSeries(series);
    setSeriesEpisodes([]);
    try {
      const res = await window.kunaAPI.jellyfin({
        path: `/Shows/${series.Id}/Episodes?UserId=${cfg.jellyfinUserId}&Fields=Overview,MediaSources,UserData,Chapters`,
      });
      setSeriesEpisodes(res.Items || []);
    } catch (_) {}
  }

  function findSavedPlayNowProgress(itemOrDl) {
    const map = playNowProgressRef.current || {};
    const hash = itemOrDl?.playNow?.hash || itemOrDl?.playNowHash;
    if (hash && map[hash]) return map[hash];
    const tmdb = String(itemOrDl?.tmdbId || itemOrDl?.ProviderIds?.Tmdb || itemOrDl?.ProviderIds?.tmdb || '');
    const titleLower = (itemOrDl?.title || itemOrDl?.Name || '').toLowerCase();
    for (const v of Object.values(map)) {
      if (tmdb && v.tmdbId && String(v.tmdbId) === tmdb) return v;
      if (titleLower && (v.title || '').toLowerCase() === titleLower) return v;
    }
    return null;
  }

  function jellyfinPoster(id, width = 400) {
    if (!cfg?.activeJellyfinURL) return '';
    return `${cfg.activeJellyfinURL}/Items/${id}/Images/Primary?maxWidth=${width}&quality=90`;
  }

  function jellyfinBackdrop(id, width = 800) {
    if (!cfg?.activeJellyfinURL) return '';
    return `${cfg.activeJellyfinURL}/Items/${id}/Images/Backdrop?maxWidth=${width}&quality=85`;
  }

  function startPlayback(item) {
    const cached = item?.Id ? prewarmMapRef.current.get(item.Id) : null;
    const pre = item.prewarmedPlayback || (cached && Date.now() - cached.ts < 90000 ? cached.resolved : null);
    let nextItem = pre ? { ...item, prewarmedPlayback: pre } : { ...item };

    // Carry over saved Play Now progress when resuming mid-download or after fresh Library import
    if (nextItem.handoffResumeSeconds == null) {
      const hasJfProgress = (nextItem.UserData?.PlaybackPositionTicks || 0) > 150000000;
      if (!hasJfProgress) {
        const savedPn = findSavedPlayNowProgress(nextItem);
        if (savedPn?.positionSeconds > 15) {
          nextItem.handoffResumeSeconds = savedPn.positionSeconds;
        }
      }
    }

    setPlayingItem(nextItem);
    setNextEpisode(null);

    // Resolve Next Episode + Chapters for TV episodes to power Netflix-style Up Next auto-play
    if (nextItem.Type === 'Episode' && nextItem.SeriesId && cfg?.jellyfinUserId) {
      window.kunaAPI.jellyfin({
        path: `/Shows/${nextItem.SeriesId}/Episodes?UserId=${cfg.jellyfinUserId}&Fields=Overview,MediaSources,UserData,Chapters`,
      }).then((res) => {
        const eps = res?.Items || [];
        const idx = eps.findIndex((e) => e.Id === nextItem.Id);
        if (idx >= 0) {
          if (eps[idx].Chapters && !nextItem.Chapters) {
            setPlayingItem((cur) => (cur && cur.Id === nextItem.Id ? { ...cur, Chapters: eps[idx].Chapters } : cur));
          }
          const nxt = eps[idx + 1] || null;
          setNextEpisode(nxt);
          if (nxt) scheduleHoverPrewarm(nxt);
        }
      }).catch(() => {});
    }
  }

  function findJellyfinMatch(seerrItem) {
    const tmdb = String(seerrItem.id);
    const isTV = seerrItem.mediaType === 'tv' || (!seerrItem.title && !!seerrItem.name);
    const pool = isTV ? libShows : libMovies;
    return pool.find((i) => i.ProviderIds?.Tmdb === tmdb || i.ProviderIds?.tmdb === tmdb);
  }

  const displayedLibrary = libFilter === 'movies' ? libMovies : libFilter === 'tv' ? libShows : [...libMovies, ...libShows];

  return (
    <div className="app-shell">
      {/* Custom Windows Titlebar */}
      <div className="titlebar">
        <div className="titlebar-brand">
          <Film size={17} color="#60a5fa" />
          <span>Cinera</span>
        </div>

        {signedIn && (
          <nav className="top-tabs">
            <button className={`top-tab ${tab === 'discover' ? 'active' : ''}`} onClick={() => setTab('discover')}>
              <Film size={15} /> Discover
            </button>
            <button className={`top-tab ${tab === 'library' ? 'active' : ''}`} onClick={() => { setTab('library'); refreshLibrary(); }}>
              <PlaySquare size={15} /> Library
            </button>
          </nav>
        )}

        <div className="titlebar-right">
          {signedIn && (
            <>
              <button
                className={`icon-nav-btn ${tab === 'watchlist' ? 'active' : ''}`}
                title="Watchlist"
                onClick={() => { setTab('watchlist'); refreshWatchlist(); }}
              >
                <Bookmark size={16} />
              </button>
              <button
                className={`icon-nav-btn ${tab === 'search' ? 'active' : ''}`}
                title="Search"
                onClick={() => setTab('search')}
              >
                <Search size={16} />
              </button>
              <button
                className={`icon-nav-btn ${tab === 'downloads' ? 'active' : ''}`}
                title="Downloads"
                onClick={() => { setTab('downloads'); refreshDownloads(); }}
              >
                <ArrowDownCircle size={16} />
                {(activeDownloads.length + queuedRequests.length) > 0 && (
                  <span className="icon-badge">{activeDownloads.length + queuedRequests.length}</span>
                )}
              </button>
              <button
                className={`icon-nav-btn ${tab === 'settings' ? 'active' : ''}`}
                title="Settings"
                onClick={() => setTab('settings')}
              >
                <Settings size={16} />
              </button>
              <div className="titlebar-divider" />
            </>
          )}
          <div className="win-controls">
            <button className="win-btn" onClick={() => window.kunaAPI.win.minimize()}><Minus size={14} /></button>
            <button className="win-btn" onClick={() => window.kunaAPI.win.maximize()}><Square size={12} /></button>
            <button className="win-btn close" onClick={() => window.kunaAPI.win.close()}><X size={15} /></button>
          </div>
        </div>
      </div>

      {!signedIn ? (
        <div style={{ flex: 1, display: 'flex', alignItems: 'center', justifyContent: 'center', padding: 32 }}>
          <form className="glass-card" onSubmit={handleSignIn} style={{ width: '100%', maxWidth: 400, padding: 30, display: 'flex', flexDirection: 'column', gap: 14 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginBottom: 4 }}>
              <Film size={28} color="#60a5fa" />
              <div>
                <div style={{ fontSize: 21, fontWeight: 800 }}>Sign In</div>
                <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>One sign-in unlocks your library, watchlist, and downloads.</div>
              </div>
            </div>

            <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>USERNAME</label>
            <input className="input" value={loginForm.username} onChange={(e) => setLoginForm({ ...loginForm, username: e.target.value })} />

            <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>PASSWORD</label>
            <input className="input" type="password" value={loginForm.password} onChange={(e) => setLoginForm({ ...loginForm, password: e.target.value })} autoFocus />

            {loginErr && <div style={{ color: '#f87171', fontSize: 13 }}>{loginErr}</div>}

            <button className="btn-primary" type="submit" disabled={loginBusy || !loginForm.password} style={{ marginTop: 6 }}>
              {loginBusy ? 'Signing in…' : 'Sign In'}
            </button>

            <button
              type="button"
              onClick={() => setShowLoginAdvanced((v) => !v)}
              style={{ background: 'none', border: 'none', color: 'var(--muted)', fontSize: 12, cursor: 'pointer', padding: '4px 0', alignSelf: 'center' }}
            >
              {showLoginAdvanced ? 'Hide Server Options' : 'Server Options'}
            </button>

            {showLoginAdvanced && (
              <div style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 4, borderTop: '1px solid rgba(255,255,255,0.08)' }}>
                <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>CATALOG SERVER</label>
                <input className="input" value={loginForm.localSeerrURL} onChange={(e) => setLoginForm({ ...loginForm, localSeerrURL: e.target.value })} />

                <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>MEDIA SERVER</label>
                <input className="input" value={loginForm.localJellyfinURL} onChange={(e) => setLoginForm({ ...loginForm, localJellyfinURL: e.target.value })} />
              </div>
            )}
          </form>
        </div>
      ) : (
        <div className="workspace">
          {/* Main Content */}
          <main className="content">
            {tab === 'discover' && (
              <>
                {activeDownloads.length > 0 && (
                  <div className="glass-card" onClick={() => setTab('downloads')} style={{ padding: 16, marginBottom: 24, cursor: 'pointer', borderColor: 'rgba(59,130,246,0.38)' }}>
                    <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: 8 }}>
                      <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 700, fontSize: 14 }}>
                        <span className="live-dot" /> Downloading: {activeDownloads[0].title}
                      </div>
                      <div style={{ fontSize: 13, fontWeight: 700, color: '#60a5fa' }}>
                        {(activeDownloads[0].progress * 100).toFixed(1)}%
                        {formatSpeed(activeDownloads[0].speed) ? ` · ${formatSpeed(activeDownloads[0].speed)}` : ''}
                        {formatETA(activeDownloads[0].eta) ? ` · ${formatETA(activeDownloads[0].eta)}` : ''}
                      </div>
                    </div>
                    <div className="progress-track">
                      <div className="progress-fill" style={{ width: `${Math.round(activeDownloads[0].progress * 100)}%` }} />
                    </div>
                  </div>
                )}

                {(() => {
                  const featuredList = trending.filter((t) => t.backdropPath).slice(0, 5);
                  const hero = featuredList[heroIdx % Math.max(1, featuredList.length)];
                  if (!hero) return null;
                  const heroMatch = findJellyfinMatch(hero);
                  const heroInWL = isInWatchlist(hero);
                  const heroYear = (hero.releaseDate || hero.firstAirDate || '').slice(0, 4);
                  return (
                    <div className="hero-banner">
                      <img className="hero-backdrop" src={`https://image.tmdb.org/t/p/w1280${hero.backdropPath}`} alt={hero.title || hero.name} />
                      <div className="hero-vignette" />
                      <div className="hero-content">
                        <div className="hero-eyebrow">Featured</div>
                        <div className="hero-title">{hero.title || hero.name}</div>
                        <div className="hero-meta">
                          {heroYear && <span>{heroYear}</span>}
                          <span>{hero.mediaType === 'tv' ? 'TV Show' : 'Movie'}</span>
                          {hero.voteAverage ? <span>★ {hero.voteAverage.toFixed(1)}</span> : null}
                        </div>
                        {hero.overview && <div className="hero-overview">{hero.overview}</div>}
                        <div className="hero-actions">
                          {heroMatch && heroMatch.Type !== 'Series' ? (
                            <button className="btn-hero-primary" onClick={() => startPlayback(heroMatch)}>
                              <Play size={16} fill="currentColor" /> Play Now
                            </button>
                          ) : (
                            <button className="btn-hero-primary" onClick={() => setSelectedSeerrItem(hero)}>
                              <Play size={16} fill="currentColor" /> Details &amp; Download
                            </button>
                          )}
                          <button className="btn-hero-secondary" onClick={() => toggleWatchlist(hero)}>
                            <Bookmark size={15} fill={heroInWL ? 'currentColor' : 'none'} />
                            {heroInWL ? 'In Watchlist' : 'Watchlist'}
                          </button>
                        </div>
                      </div>
                      {featuredList.length > 1 && (
                        <div className="hero-dots">
                          {featuredList.map((f, i) => (
                            <button
                              key={f.id}
                              className={`hero-dot ${i === (heroIdx % featuredList.length) ? 'active' : ''}`}
                              onClick={() => setHeroIdx(i)}
                              aria-label={`Featured ${i + 1}`}
                            />
                          ))}
                        </div>
                      )}
                    </div>
                  );
                })()}

                <PosterShelf title="Trending Now" items={trending} onSelect={setSelectedSeerrItem} />
                <PosterShelf title="Popular Movies" items={popMovies} onSelect={setSelectedSeerrItem} />
                <PosterShelf title="Popular TV Shows" items={popTV} onSelect={setSelectedSeerrItem} />
              </>
            )}

            {tab === 'library' && (
              <>
                {(() => {
                  const libHero = continueWatching[0] || libMovies[0] || libShows[0];
                  if (!libHero) return null;
                  const pct = Math.round(libHero.UserData?.PlayedPercentage || 0);
                  const video = libHero.MediaSources?.[0]?.MediaStreams?.find((s) => s.Type === 'Video');
                  const is4K = (video?.Width || 0) >= 3800;
                  const isHDR = (video?.VideoRange || '').toLowerCase().includes('hdr');
                  const isResuming = pct > 1 && pct < 96;
                  return (
                    <div
                      className="hero-banner"
                      style={{ height: 320 }}
                      onMouseEnter={() => libHero.Type !== 'Series' && scheduleHoverPrewarm(libHero)}
                    >
                      <img
                        className="hero-backdrop"
                        src={jellyfinBackdrop(libHero.SeriesId || libHero.Id)}
                        alt={libHero.Name}
                        onError={(e) => { e.currentTarget.src = jellyfinPoster(libHero.Id); }}
                      />
                      <div className="hero-vignette" />
                      <div className="hero-content">
                        <div className="hero-eyebrow">{isResuming ? `Continue Watching · ${pct}%` : 'In Your Library'}</div>
                        <div className="hero-title">{libHero.SeriesName || libHero.Name}</div>
                        <div className="hero-meta">
                          {libHero.ProductionYear && <span>{libHero.ProductionYear}</span>}
                          {is4K && <span className="badge blue">4K</span>}
                          {isHDR && <span className="badge gold">HDR</span>}
                        </div>
                        {libHero.Overview && <div className="hero-overview">{libHero.Overview}</div>}
                        <div className="hero-actions">
                          <button
                            className="btn-hero-primary"
                            onClick={() => libHero.Type === 'Series' ? openSeries(libHero) : startPlayback(libHero)}
                          >
                            <Play size={16} fill="currentColor" /> {isResuming ? 'Resume' : 'Play'}
                          </button>
                        </div>
                      </div>
                    </div>
                  );
                })()}

                {(() => {
                  const activePnContinue = activeDownloads
                    .map((dl) => {
                      const saved = findSavedPlayNowProgress(dl);
                      if (!saved || !(saved.positionSeconds > 15) || !dl.playNow?.readyToStart || !dl.playNow?.streamURL) return null;
                      const dur = saved.durationSeconds || dl.playNow?.durationSeconds || 7200;
                      const pct = Math.min(99, Math.round((saved.positionSeconds / dur) * 100));
                      return { dl, saved, pct };
                    })
                    .filter(Boolean);
                  if (continueWatching.length === 0 && activePnContinue.length === 0) return null;
                  return (
                    <div style={{ marginBottom: 28 }}>
                      <div className="section-header">
                        <div className="section-title">Continue Watching</div>
                      </div>
                      <div className="poster-row">
                        {activePnContinue.map(({ dl, saved, pct }) => (
                          <div
                            key={`pn-cw-${dl.id}`}
                            className="cw-card"
                            onClick={() => startPlayback({
                              Id: 'playnow',
                              Name: dl.title,
                              tmdbId: dl.tmdbId,
                              playNowHash: dl.playNow?.hash,
                              directHLSURL: dl.playNow.streamURL,
                              durationSeconds: dl.playNow?.durationSeconds,
                              handoffResumeSeconds: saved.positionSeconds,
                            })}
                          >
                            <div className="cw-thumb">
                              {dl.backdropPath || dl.posterPath ? (
                                <img src={`https://image.tmdb.org/t/p/w780${dl.backdropPath || dl.posterPath}`} alt={dl.title} />
                              ) : null}
                              <div className="poster-badges">
                                <span className="badge green">Downloading {Math.round(dl.progress * 100)}%</span>
                              </div>
                              <div style={{ position: 'absolute', bottom: 8, left: 10, right: 10 }}>
                                <div className="progress-track">
                                  <div className="progress-fill" style={{ width: `${pct}%` }} />
                                </div>
                              </div>
                            </div>
                            <div className="poster-title">{dl.title}</div>
                            <div className="poster-sub">{pct}% watched · Play Now</div>
                          </div>
                        ))}
                        {continueWatching.map((item) => {
                          const pct = item.UserData?.PlayedPercentage || 0;
                          return (
                            <div key={item.Id} className="cw-card" onMouseEnter={() => scheduleHoverPrewarm(item)} onClick={() => startPlayback(item)}>
                              <div className="cw-thumb">
                                <img src={jellyfinBackdrop(item.SeriesId || item.Id)} alt={item.Name} onError={(e) => { e.currentTarget.src = jellyfinPoster(item.Id); }} />
                                <div style={{ position: 'absolute', bottom: 8, left: 10, right: 10 }}>
                                  <div className="progress-track">
                                    <div className="progress-fill" style={{ width: `${Math.min(100, Math.round(pct))}%` }} />
                                  </div>
                                </div>
                              </div>
                              <div className="poster-title">{item.SeriesName || item.Name}</div>
                              <div className="poster-sub">{item.SeriesName ? item.Name : `${Math.round(pct)}% watched`}</div>
                            </div>
                          );
                        })}
                      </div>
                    </div>
                  );
                })()}

                <div className="section-header">
                  <div style={{ display: 'flex', alignItems: 'center', gap: 12 }}>
                    <div className="section-title">Your Library</div>
                    <div style={{ display: 'flex', gap: 6 }}>
                      {[['all', 'All'], ['movies', 'Movies'], ['tv', 'TV Shows']].map(([id, label]) => (
                        <button key={id} className={libFilter === id ? 'btn-primary' : 'btn-secondary'} style={{ padding: '5px 12px', fontSize: 12 }} onClick={() => setLibFilter(id)}>
                          {label}
                        </button>
                      ))}
                    </div>
                  </div>
                </div>

                <div className="poster-grid">
                  {activeDownloads
                    .filter((dl) => {
                      if (libFilter === 'movies' && dl.mediaType === 'tv') return false;
                      if (libFilter === 'tv' && dl.mediaType !== 'tv') return false;
                      const dlTmdb = dl.tmdbId ? String(dl.tmdbId) : '';
                      return !displayedLibrary.some((m) => dlTmdb && String(m.ProviderIds?.Tmdb || m.ProviderIds?.tmdb || '') === dlTmdb);
                    })
                    .map((dl) => {
                      const pn = dl.playNow;
                      const canPlay = !!(pn?.readyToStart && pn.streamURL);
                      const saved = findSavedPlayNowProgress(dl);
                      return (
                        <div
                          key={`lib-dl-${dl.id}`}
                          className="poster-card"
                          onClick={() => {
                            if (canPlay) {
                              startPlayback({
                                Id: 'playnow',
                                Name: dl.title,
                                tmdbId: dl.tmdbId,
                                playNowHash: pn.hash,
                                directHLSURL: pn.streamURL,
                                durationSeconds: pn.durationSeconds,
                                handoffResumeSeconds: saved?.positionSeconds > 15 ? saved.positionSeconds : undefined,
                              });
                            } else {
                              setTab('downloads');
                            }
                          }}
                        >
                          <div className="poster-frame">
                            {dl.posterPath ? (
                              <img src={`https://image.tmdb.org/t/p/w342${dl.posterPath}`} alt={dl.title} style={{ opacity: canPlay ? 0.92 : 0.65 }} />
                            ) : (
                              <div style={{ width: '100%', height: '100%', display: 'flex', alignItems: 'center', justifyContent: 'center', color: 'var(--muted)' }}>
                                <ArrowDownCircle size={32} />
                              </div>
                            )}
                            <div className="poster-badges">
                              <span className={`badge ${canPlay ? 'green' : 'blue'}`}>
                                {canPlay ? 'Play Now' : `${Math.round(dl.progress * 100)}%`}
                              </span>
                            </div>
                            <div style={{ position: 'absolute', bottom: 8, left: 8, right: 8 }}>
                              <div className="progress-track">
                                <div
                                  className="progress-fill"
                                  style={{
                                    width: `${Math.max(4, Math.round(dl.progress * 100))}%`,
                                    background: canPlay ? 'linear-gradient(90deg, #16a34a, #4ade80)' : undefined,
                                  }}
                                />
                              </div>
                            </div>
                          </div>
                          <div className="poster-title">{dl.title}</div>
                          <div className="poster-sub">
                            {canPlay
                              ? (saved?.positionSeconds > 15 ? `Downloading ${Math.round(dl.progress * 100)}% · Resume` : `Downloading ${Math.round(dl.progress * 100)}% · Ready`)
                              : `Downloading ${Math.round(dl.progress * 100)}%`}
                          </div>
                        </div>
                      );
                    })}
                  {displayedLibrary.map((item) => {
                    const video = item.MediaSources?.[0]?.MediaStreams?.find((s) => s.Type === 'Video');
                    const is4K = (video?.Width || 0) >= 3800;
                    const isHDR = (video?.VideoRange || '').toLowerCase().includes('hdr');
                    return (
                      <div key={item.Id} className="poster-card" onMouseEnter={() => item.Type !== 'Series' && scheduleHoverPrewarm(item)} onClick={() => item.Type === 'Series' ? openSeries(item) : startPlayback(item)}>
                        <div className="poster-frame">
                          <img src={jellyfinPoster(item.Id)} alt={item.Name} />
                          <button
                            className="poster-trash-btn"
                            title={`Remove ${item.Name} from Library`}
                            onClick={(e) => {
                              e.stopPropagation();
                              setConfirmDeleteItem(item);
                            }}
                          >
                            <Trash2 size={13} />
                          </button>
                          <div className="poster-badges">
                            {is4K && <span className="badge blue">4K</span>}
                            {isHDR && <span className="badge gold">HDR</span>}
                          </div>
                        </div>
                        <div className="poster-title">{item.Name}</div>
                        <div className="poster-sub">{item.ProductionYear || (item.Type === 'Series' ? 'TV Series' : '')}</div>
                      </div>
                    );
                  })}
                </div>
              </>
            )}

            {tab === 'search' && (
              <>
                <div style={{ marginBottom: 22 }}>
                  <input
                    className="input"
                    placeholder="Search movies & TV shows to request…"
                    value={searchQuery}
                    onChange={(e) => setSearchQuery(e.target.value)}
                    autoFocus
                    style={{ fontSize: 16, padding: '14px 18px' }}
                  />
                </div>
                <div className="poster-grid">
                  {searchResults.map((item) => (
                    <div key={`${item.mediaType}-${item.id}`} className="poster-card" onClick={() => setSelectedSeerrItem(item)}>
                      <div className="poster-frame">
                        {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
                        <div className="poster-badges">
                          {item.mediaInfo?.status === 5 && <span className="badge green">Available</span>}
                        </div>
                      </div>
                      <div className="poster-title">{item.title || item.name}</div>
                      <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
                    </div>
                  ))}
                </div>
              </>
            )}

            {tab === 'watchlist' && (
              <>
                <div className="section-header">
                  <div className="section-title">Watchlist</div>
                </div>
                {watchlist.length === 0 ? (
                  <div style={{ fontSize: 14, color: 'var(--muted)', paddingTop: 12 }}>
                    Nothing saved yet — click any movie or show and hit Save to Watchlist.
                  </div>
                ) : (
                  <div className="poster-grid">
                    {watchlist.map((item) => (
                      <div key={`wl-${item.mediaType}-${item.id}`} className="poster-card" style={{ width: 'auto' }} onClick={() => setSelectedSeerrItem(item)}>
                        <div className="poster-frame">
                          {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
                        </div>
                        <div className="poster-title">{item.title || item.name}</div>
                        <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
                      </div>
                    ))}
                  </div>
                )}
              </>
            )}

            {tab === 'downloads' && (
              <>
                {activeDownloads.length === 0 && queuedRequests.length === 0 ? (
                  <div style={{ fontSize: 14, color: 'var(--muted)', paddingTop: 12 }}>No active downloads</div>
                ) : (
                  <>
                    {activeDownloads.length > 0 && (
                      <>
                        <div className="section-header">
                          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                            <div className="section-title">Downloading</div>
                          </div>
                        </div>
                        <div style={{ display: 'flex', flexDirection: 'column', gap: 12, marginBottom: 28 }}>
                    {activeDownloads.map((dl) => {
                      const pn = dl.playNow;
                      const threshPct = pn && pn.readyThreshold < 0.96 ? Math.round(pn.readyThreshold * 100) : null;
                      return (
                      <div key={dl.id} className="glass-card" style={{ padding: 18 }}>
                        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 10 }}>
                          <div style={{ fontWeight: 700 }}>{dl.title}</div>
                          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
                            {pn?.readyToStart && pn.streamURL && (
                              <button
                                className="btn-primary"
                                style={{ padding: '6px 14px', fontSize: 12, background: 'linear-gradient(135deg, #16a34a, #22c55e)', borderColor: 'rgba(74,222,128,0.5)' }}
                                onClick={() => {
                                  const saved = findSavedPlayNowProgress(dl);
                                  startPlayback({
                                    Id: 'playnow',
                                    Name: dl.title,
                                    tmdbId: dl.tmdbId,
                                    playNowHash: pn.hash,
                                    directHLSURL: pn.streamURL,
                                    durationSeconds: pn.durationSeconds,
                                    handoffResumeSeconds: saved?.positionSeconds > 15 ? saved.positionSeconds : undefined,
                                  });
                                }}
                              >
                                <Play size={13} fill="white" /> Play Now
                              </button>
                            )}
                            <div style={{ fontWeight: 700, color: pn?.readyToStart ? '#4ade80' : '#60a5fa' }}>{(dl.progress * 100).toFixed(1)}%</div>
                          </div>
                        </div>
                        <div style={{ position: 'relative', marginBottom: 10 }}>
                          <div className="progress-track">
                            <div
                              className="progress-fill"
                              style={{
                                width: `${Math.round(dl.progress * 100)}%`,
                                background: pn?.readyToStart ? 'linear-gradient(90deg, #16a34a, #4ade80)' : undefined,
                              }}
                            />
                          </div>
                          {threshPct != null && (
                            <div
                              title={`Ready to Start at ${threshPct}%`}
                              style={{
                                position: 'absolute',
                                top: -3,
                                left: `${threshPct}%`,
                                width: 3,
                                height: 11,
                                borderRadius: 2,
                                background: pn?.readyToStart ? '#4ade80' : '#ffffff',
                                boxShadow: '0 0 6px rgba(0,0,0,0.8)',
                              }}
                            />
                          )}
                        </div>
                        <div style={{ display: 'flex', justifyContent: 'space-between', fontSize: 12, color: 'var(--muted)' }}>
                          <span>
                            {formatBytes(dl.downloaded)} / {formatBytes(dl.size)}
                            {threshPct != null && !pn?.readyToStart
                              ? ` · Start buffer ${((pn.contiguousProgress || 0) * 100).toFixed(1)}% / ${threshPct}%${pn.secondsUntilReady ? ` (~${Math.max(1, Math.round(pn.secondsUntilReady / 60))}m)` : ''}`
                              : ''}
                          </span>
                          <span>
                            {formatSpeed(dl.speed) ? `${formatSpeed(dl.speed)} · ` : ''}
                            {formatETA(dl.eta) || dl.timeLeft || 'Downloading…'}
                          </span>
                        </div>
                      </div>
                    );})}
                        </div>
                      </>
                    )}

                    {queuedRequests.length > 0 && (
                      <>
                        <div className="section-header">
                          <div className="section-title">Queued</div>
                        </div>
                        <div style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
                          {queuedRequests.map((q) => (
                            <div
                              key={q.id}
                              className="glass-card"
                              style={{
                                padding: 14,
                                display: 'flex',
                                alignItems: 'center',
                                gap: 14,
                                ...(q.isStuck ? { borderColor: 'rgba(245,158,11,0.45)', background: 'rgba(245,158,11,0.07)' } : {}),
                              }}
                            >
                              {q.posterPath && (
                                <img
                                  src={`https://image.tmdb.org/t/p/w154${q.posterPath}`}
                                  alt={q.title}
                                  style={{ width: 42, height: 63, borderRadius: 8, objectFit: 'cover' }}
                                />
                              )}
                              <div style={{ flex: 1, minWidth: 0 }}>
                                <div style={{ fontWeight: 700, fontSize: 14, display: 'flex', alignItems: 'center', gap: 6 }}>
                                  {q.isStuck && <AlertTriangle size={15} color="#fbbf24" />}
                                  {q.title}
                                </div>
                                <div style={{ fontSize: 12.5, color: q.isStuck ? '#fde68a' : 'var(--muted)', marginTop: 3 }}>
                                  {!q.isStuck
                                    ? 'Finding best quality…'
                                    : q.noDigitalRelease
                                      ? 'Still in theaters — not available in HD yet'
                                      : 'Not available in HD yet'}
                                </div>
                              </div>
                              <div style={{ display: 'flex', gap: 8 }}>
                                {q.isStuck && q.tmdbId && (
                                  <button
                                    className="btn-secondary"
                                    style={{ padding: '6px 12px', fontSize: 12, color: '#93c5fd', borderColor: 'rgba(96,165,250,0.4)' }}
                                    disabled={movingRequestIds.has(q.id)}
                                    onClick={() => moveQueuedToWatchlist(q)}
                                  >
                                    <Bookmark size={13} /> {movingRequestIds.has(q.id) ? 'Moving…' : 'Move to Watchlist'}
                                  </button>
                                )}
                                <button
                                  className="btn-secondary"
                                  style={{ padding: '6px 12px', fontSize: 12, color: '#f87171', borderColor: 'rgba(248,113,113,0.35)' }}
                                  disabled={movingRequestIds.has(q.id)}
                                  onClick={async () => {
                                    await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/request/${q.id}` }).catch(() => {});
                                    if (q.mediaId) {
                                      await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/media/${q.mediaId}` }).catch(() => {});
                                    }
                                    refreshDownloads();
                                  }}
                                >
                                  Cancel
                                </button>
                              </div>
                            </div>
                          ))}
                        </div>
                      </>
                    )}
                  </>
                )}
              </>
            )}

            {tab === 'settings' && cfg && (
              <div style={{ maxWidth: 520, display: 'flex', flexDirection: 'column', gap: 18 }}>
                <div className="section-title">Settings</div>
                <div className="glass-card" style={{ padding: 20, display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12 }}>
                  <div>
                    <div style={{ fontWeight: 700, fontSize: 15 }}>Account</div>
                    <div style={{ fontSize: 13, color: 'var(--muted)', marginTop: 3 }}>
                      Signed in as <strong style={{ color: '#f8fafc' }}>{cfg.username || loginForm.username || 'User'}</strong>
                    </div>
                  </div>
                  <button className="btn-secondary" style={{ color: '#f87171', borderColor: 'rgba(248,113,113,0.35)' }} onClick={handleSignOut}>
                    <LogOut size={15} /> Sign Out
                  </button>
                </div>

                <div className="glass-card" style={{ padding: 20, display: 'flex', flexDirection: 'column', gap: 12 }}>
                  <button
                    type="button"
                    onClick={() => setShowSettingsAdvanced((v) => !v)}
                    style={{
                      display: 'flex',
                      alignItems: 'center',
                      justifyContent: 'space-between',
                      background: 'none',
                      border: 'none',
                      color: 'inherit',
                      padding: 0,
                      cursor: 'pointer',
                      fontWeight: 700,
                      fontSize: 14,
                    }}
                  >
                    <span>Advanced & Server</span>
                    <span style={{ fontSize: 12, color: 'var(--muted)', fontWeight: 500 }}>
                      {showSettingsAdvanced ? 'Hide' : (cfg.activeRoute === 'remote' ? 'Remote' : 'Local Network')}
                    </span>
                  </button>

                  {showSettingsAdvanced && (
                    <div style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 8, borderTop: '1px solid rgba(255,255,255,0.08)' }}>
                      <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>
                        Connection: <strong style={{ color: 'white' }}>{cfg.activeRoute === 'remote' ? 'Remote' : 'Local Network'}</strong>
                      </div>
                      <label style={{ fontSize: 11, color: 'var(--muted)' }}>LOCAL CATALOG SERVER</label>
                      <input className="input" value={cfg.localSeerrURL} onChange={(e) => setCfg({ ...cfg, localSeerrURL: e.target.value })} />
                      <label style={{ fontSize: 11, color: 'var(--muted)' }}>REMOTE CATALOG SERVER</label>
                      <input className="input" value={cfg.remoteSeerrURL} onChange={(e) => setCfg({ ...cfg, remoteSeerrURL: e.target.value })} />
                      <label style={{ fontSize: 11, color: 'var(--muted)' }}>LOCAL MEDIA SERVER</label>
                      <input className="input" value={cfg.localJellyfinURL} onChange={(e) => setCfg({ ...cfg, localJellyfinURL: e.target.value })} />
                      <label style={{ fontSize: 11, color: 'var(--muted)' }}>REMOTE MEDIA SERVER</label>
                      <input className="input" value={cfg.remoteJellyfinURL} onChange={(e) => setCfg({ ...cfg, remoteJellyfinURL: e.target.value })} />
                      <button
                        className="btn-primary"
                        onClick={async () => {
                          const updated = await window.kunaAPI.state.update({
                            localSeerrURL: cfg.localSeerrURL,
                            remoteSeerrURL: cfg.remoteSeerrURL,
                            localJellyfinURL: cfg.localJellyfinURL,
                            remoteJellyfinURL: cfg.remoteJellyfinURL,
                          });
                          setCfg(updated);
                        }}
                      >
                        Save & Reconnect
                      </button>
                    </div>
                  )}
                </div>
              </div>
            )}
          </main>
        </div>
      )}

      {/* Seerr Request / Detail Modal */}
      {selectedSeerrItem && (
        <RequestModal
          item={selectedSeerrItem}
          jellyfinMatch={findJellyfinMatch(selectedSeerrItem)}
          profiles={(selectedSeerrItem.mediaType === 'tv' || (!selectedSeerrItem.title && !!selectedSeerrItem.name)) ? tvProfiles : movieProfiles}
          inWatchlist={isInWatchlist(selectedSeerrItem)}
          onToggleWatchlist={toggleWatchlist}
          onPlay={(jfItem) => { setSelectedSeerrItem(null); startPlayback(jfItem); }}
          onRequested={() => setTimeout(refreshDownloads, 1500)}
          onClose={() => setSelectedSeerrItem(null)}
        />
      )}

      {/* TV Series Episodes Modal */}
      {selectedSeries && (
        <div className="modal-backdrop" onClick={() => setSelectedSeries(null)}>
          <div className="modal-panel" style={{ padding: 24 }} onClick={(e) => e.stopPropagation()}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: 16 }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 20, fontWeight: 800 }}>
                <Tv size={20} color="#60a5fa" /> {selectedSeries.Name}
              </div>
              <button className="btn-secondary" onClick={() => setSelectedSeries(null)}><X size={16} /></button>
            </div>
            <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
              {seriesEpisodes.map((ep) => (
                <button
                  key={ep.Id}
                  className="btn-secondary"
                  style={{ justifyContent: 'space-between', padding: '12px 16px' }}
                  onClick={() => { setSelectedSeries(null); startPlayback(ep); }}
                >
                  <span>S{String(ep.ParentIndexNumber || 0).padStart(2, '0')}E{String(ep.IndexNumber || 0).padStart(2, '0')} · {ep.Name}</span>
                  <Play size={14} />
                </button>
              ))}
              {seriesEpisodes.length === 0 && <div style={{ color: 'var(--muted)' }}>Loading episodes…</div>}
            </div>
          </div>
        </div>
      )}

      {/* Stuck-Request Notification Toast */}
      {toast && (
        <div
          className="glass-card"
          style={{
            position: 'fixed',
            bottom: 22,
            right: 22,
            width: 390,
            padding: 16,
            zIndex: 80,
            background: 'rgba(18, 24, 38, 0.94)',
            borderColor: 'rgba(245, 158, 11, 0.5)',
            display: 'flex',
            flexDirection: 'column',
            gap: 10,
          }}
        >
          <div style={{ display: 'flex', alignItems: 'flex-start', justifyContent: 'space-between', gap: 10 }}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 700, fontSize: 13.5, color: '#fde68a' }}>
              <AlertTriangle size={16} color="#fbbf24" /> {toast.title}
            </div>
            <button className="win-btn" style={{ width: 24, height: 24 }} onClick={() => setToast(null)}>
              <X size={14} />
            </button>
          </div>
          <div style={{ fontSize: 12.5, color: 'var(--muted)', lineHeight: 1.45 }}>{toast.body}</div>
          <div style={{ display: 'flex', gap: 8 }}>
            {toast.request?.tmdbId && (
              <button
                className="btn-primary"
                style={{ flex: 1, padding: '7px 12px', fontSize: 12 }}
                disabled={movingRequestIds.has(toast.request.id)}
                onClick={async () => {
                  const moved = await moveQueuedToWatchlist(toast.request);
                  if (moved) setToast(null);
                }}
              >
                <Bookmark size={13} /> {movingRequestIds.has(toast.request.id) ? 'Moving…' : 'Move to Watchlist'}
              </button>
            )}
            <button
              className="btn-secondary"
              style={{ padding: '7px 12px', fontSize: 12 }}
              onClick={() => { setTab('downloads'); setToast(null); }}
            >
              View
            </button>
          </div>
        </div>
      )}

      {/* Silent pre-buffered Direct Play video while Handoff pill is visible for instant Switch Here */}
      {signedIn && !playingItem && handoffWarmURL && (
        <video
          key={handoffWarmURL}
          src={handoffWarmURL}
          preload="auto"
          muted
          playsInline
          style={{ position: 'fixed', width: 1, height: 1, opacity: 0, pointerEvents: 'none', left: -9999 }}
        />
      )}

      {/* Floating Cross-Device Handoff Pill */}
      {signedIn && !playingItem && handoffRemote && (
        <div
          className="glass-card"
          style={{
            position: 'fixed',
            bottom: 22,
            left: '50%',
            transform: 'translateX(-50%)',
            zIndex: 75,
            padding: '10px 14px 10px 18px',
            borderRadius: 999,
            background: 'rgba(15, 23, 42, 0.92)',
            borderColor: 'rgba(96, 165, 250, 0.42)',
            display: 'flex',
            alignItems: 'center',
            gap: 14,
            boxShadow: '0 14px 36px rgba(0,0,0,0.55)',
          }}
        >
          <span className="live-dot" />
          <div style={{ lineHeight: 1.25 }}>
            <div style={{ fontSize: 11, color: 'var(--muted)', fontWeight: 600 }}>
              Playing on {handoffRemote.deviceName}
            </div>
            <div style={{ fontSize: 13.5, fontWeight: 700 }}>
              {handoffRemote.seriesName ? `${handoffRemote.seriesName} · ${handoffRemote.title}` : handoffRemote.title}
              {' · '}
              <span style={{ color: '#60a5fa', fontVariantNumeric: 'tabular-nums' }}>
                {(() => {
                  const s = Math.max(0, Math.floor(handoffRemote.positionSeconds || 0));
                  const h = Math.floor(s / 3600);
                  const m = Math.floor((s % 3600) / 60);
                  const r = s % 60;
                  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${String(r).padStart(2, '0')}` : `${m}:${String(r).padStart(2, '0')}`;
                })()}
              </span>
            </div>
          </div>
          <button
            className="btn-primary"
            style={{ padding: '7px 14px', fontSize: 12.5, borderRadius: 999 }}
            onClick={async () => {
              const res = await window.kunaAPI.handoff.takeover({ reuseStream: false });
              const sess = res?.session || handoffRemote;
              const libMatch = [...libraryRef.current.movies, ...libraryRef.current.shows].find((m) => m.Id === sess.itemId);
              const cached = prewarmMapRef.current.get(sess.itemId);
              const pre = cached && Date.now() - cached.ts < 90000 ? cached.resolved : null;
              setHandoffRemote(null);
              setHandoffWarmURL(null);
              startPlayback({
                ...(libMatch || {}),
                Id: sess.itemId,
                Name: sess.title,
                SeriesName: sess.seriesName || undefined,
                MediaSources: libMatch?.MediaSources || (sess.mediaSourceId ? [{ Id: sess.mediaSourceId }] : undefined),
                handoffResumeSeconds: sess.positionSeconds,
                prewarmedPlayback: pre,
              });
            }}
          >
            <Play size={13} fill="white" /> Switch Here
          </button>
        </div>
      )}

      {/* Confirm Remove from Library Modal */}
      {confirmDeleteItem && (
        <div
          onClick={() => !deletingLibraryItem && setConfirmDeleteItem(null)}
          style={{
            position: 'fixed',
            inset: 0,
            zIndex: 90,
            background: 'rgba(0, 0, 0, 0.68)',
            backdropFilter: 'blur(8px)',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            padding: 24,
          }}
        >
          <div
            className="glass-card"
            onClick={(e) => e.stopPropagation()}
            style={{ width: '100%', maxWidth: 420, padding: 24, background: 'rgba(15, 23, 42, 0.96)' }}
          >
            <div style={{ display: 'flex', alignItems: 'center', gap: 10, fontSize: 17, fontWeight: 700, marginBottom: 10 }}>
              <Trash2 size={18} color="#f87171" /> Remove from Library?
            </div>
            <div style={{ fontSize: 13.5, color: 'var(--muted)', lineHeight: 1.5, marginBottom: 20 }}>
              This removes <strong style={{ color: '#f8fafc' }}>{confirmDeleteItem.Name}</strong> and deletes its downloaded files from your library.
            </div>
            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
              <button
                className="btn-secondary"
                disabled={deletingLibraryItem}
                onClick={() => setConfirmDeleteItem(null)}
              >
                Cancel
              </button>
              <button
                className="btn-primary"
                disabled={deletingLibraryItem}
                style={{ background: '#dc2626', borderColor: '#ef4444' }}
                onClick={async () => {
                  const target = confirmDeleteItem;
                  setDeletingLibraryItem(true);
                  try {
                    const tmdbId = target.ProviderIds?.Tmdb || target.ProviderIds?.tmdb || null;
                    await window.kunaAPI.deleteFromLibrary({
                      tmdbId: tmdbId ? Number(tmdbId) : null,
                      mediaType: target.Type === 'Series' ? 'tv' : 'movie',
                      title: target.Name,
                    });
                    setLibMovies((prev) => prev.filter((m) => m.Id !== target.Id));
                    setLibShows((prev) => prev.filter((s) => s.Id !== target.Id));
                    setContinueWatching((prev) => prev.filter((c) => c.Id !== target.Id && c.SeriesId !== target.Id));
                    setConfirmDeleteItem(null);
                    setTimeout(() => refreshLibrary(), 2500);
                  } catch (err) {
                    alert(err?.message || 'Failed to remove from library');
                  } finally {
                    setDeletingLibraryItem(false);
                  }
                }}
              >
                {deletingLibraryItem ? 'Removing…' : 'Remove'}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Fullscreen Video Player */}
      {playingItem && (
        <VideoPlayerModal
          item={playingItem}
          nextEpisode={nextEpisode}
          onPlayNext={(ep) => startPlayback(ep)}
          onClose={() => {
            setPlayingItem(null);
            setNextEpisode(null);
            refreshLibrary();
            refreshDownloads();
          }}
        />
      )}
    </div>
  );
}

function PosterShelf({ title, items, onSelect }) {
  if (!items || items.length === 0) return null;
  return (
    <div>
      <div className="section-header">
        <div className="section-title">{title}</div>
      </div>
      <div className="poster-row">
        {items.map((item) => (
          <div key={`${item.mediaType || 'm'}-${item.id}`} className="poster-card" onClick={() => onSelect(item)}>
            <div className="poster-frame">
              {item.posterPath && <img loading="lazy" decoding="async" src={`https://image.tmdb.org/t/p/w342${item.posterPath}`} alt={item.title || item.name} />}
              <div className="poster-badges">
                {item.mediaInfo?.status === 5 && <span className="badge green">Available</span>}
              </div>
            </div>
            <div className="poster-title">{item.title || item.name}</div>
            <div className="poster-sub">{(item.releaseDate || item.firstAirDate || '').slice(0, 4)}</div>
          </div>
        ))}
      </div>
    </div>
  );
}
