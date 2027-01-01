import React, { useEffect, useState, useCallback, useRef } from 'react';
import {
  Film, PlaySquare, Search, ArrowDownCircle, Settings, Bookmark,
  Minus, Square, X, Play, Tv, Trash2, RefreshCw
} from 'lucide-react';
import VideoPlayerModal from './components/VideoPlayerModal.jsx';
import RequestModal from './components/RequestModal.jsx';
import { seerrHttpStatus } from './seerrHttpStatus.js';
import useDownloads from './useDownloads.js';
import SignInView from './views/SignInView.jsx';
import DiscoverView from './views/DiscoverView.jsx';
import LibraryView from './views/LibraryView.jsx';
import SearchView from './views/SearchView.jsx';
import WatchlistView from './views/WatchlistView.jsx';
import DownloadsView, { DownloadToast } from './views/DownloadsView.jsx';
import SettingsView from './views/SettingsView.jsx';

function ratingKey(item) {
  const kind = item.mediaType === 'tv' || (!item.title && !!item.name) ? 'tv' : 'movie';
  return `${kind}-${Number(item.id)}`;
}

function matchesDeletion(item, id) {
  return item.Id === id || item.SeriesId === id;
}

function restoreLibraryRows(rows, removed) {
  const updated = [...rows];
  for (const { item, index } of removed) {
    if (!updated.some((row) => row.Id === item.Id)) updated.splice(index, 0, item);
  }
  return updated;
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
  const [recommendationShelves, setRecommendationShelves] = useState([]);
  const recommendationRequest = useRef(0);
  const [trending, setTrending] = useState([]);
  const [popMovies, setPopMovies] = useState([]);
  const [popTV, setPopTV] = useState([]);
  const [movieProfiles, setMovieProfiles] = useState([]);
  const [tvProfiles, setTvProfiles] = useState([]);
  const [continueWatching, setContinueWatching] = useState([]);
  const resumeRemovals = useRef(new Set());
  const libraryRequest = useRef(0);
  const [removingDownloadResumes, setRemovingDownloadResumes] = useState(() => new Set());
  const [libMovies, setLibMovies] = useState([]);
  const [libShows, setLibShows] = useState([]);
  const [libFilter, setLibFilter] = useState('all');
  const [watchlist, setWatchlist] = useState([]);
  const watchlistRemovals = useRef(new Set());
  const watchlistRequest = useRef(0);
  const [watchedIds, setWatchedIds] = useState(() => new Set());
  const [ratingsByKey, setRatingsByKey] = useState({});
  const historyRequest = useRef(0);
  const ratingWrites = useRef(new Map());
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
  const pendingDeleteIds = useRef(new Map());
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
    const request = ++libraryRequest.current;
    const fields = 'Overview,MediaSources,ProviderIds,UserData';
    const [cw, mv, tv] = await Promise.all([
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items/Resume?Limit=12&Recursive=true&MediaTypes=Video&Fields=${fields}` }).catch(() => ({ Items: [] })),
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items?IncludeItemTypes=Movie&Recursive=true&SortBy=DateCreated,SortName&SortOrder=Descending&Fields=${fields}` }).catch(() => ({ Items: [] })),
      window.kunaAPI.jellyfin({ path: `/Users/${uid}/Items?IncludeItemTypes=Series&Recursive=true&SortBy=DateCreated,SortName&SortOrder=Descending&Fields=${fields}` }).catch(() => ({ Items: [] })),
    ]);
    if (request !== libraryRequest.current) return;
    const now = Date.now();
    for (const [id, until] of pendingDeleteIds.current) {
      if (until <= now) pendingDeleteIds.current.delete(id);
    }
    const visible = (item) => !pendingDeleteIds.current.has(item.Id) && !pendingDeleteIds.current.has(item.SeriesId);
    const resumeItems = (cw.Items || []).filter((item) => visible(item) && !resumeRemovals.current.has(item.Id));
    const movies = (mv.Items || []).filter(visible);
    const shows = (tv.Items || []).filter(visible);
    libraryRef.current = { movies, shows };
    setContinueWatching(resumeItems);
    setLibMovies(movies);
    setLibShows(shows);
    libraryLoadedRef.current = true;
    // Silently pre-warm top Continue Watching item so clicking it opens near-instantly
    if (resumeItems[0]?.Id) {
      prewarmItem(resumeItems[0]);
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
    const request = ++watchlistRequest.current;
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
      if (request === watchlistRequest.current) {
        setWatchlist(hydrated.filter((item) => !watchlistRemovals.current.has(ratingKey(item))));
      }
    } catch (_) {}
  }, []);

  const isInWatchlist = useCallback((item) => {
    const kind = item.mediaType === 'tv' || (!item.title && !!item.name) ? 'tv' : 'movie';
    return watchlist.some((w) => w.id === item.id && (w.mediaType === 'tv' || (!w.title && !!w.name)) === (kind === 'tv'));
  }, [watchlist]);

  const toggleWatchlist = useCallback(async (item) => {
    if (watchlistRemovals.current.has(ratingKey(item))) return;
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

  const {
    activeDownloads, queuedRequests, movingRequestIds, toast, setToast,
    refreshDownloads, onRequested, moveQueuedToWatchlist, findSavedPlayNowProgress,
  } = useDownloads({ libraryRef, libraryLoadedRef, tmdbCacheRef, refreshWatchlist });

  const refreshWatched = useCallback(async () => {
    const request = ++historyRequest.current;
    try {
      const res = await window.kunaAPI.history?.get();
      if (request !== historyRequest.current) return;
      if (Array.isArray(res?.watchedTmdbIds)) {
        setWatchedIds(new Set(res.watchedTmdbIds.map(Number)));
      }
      if (res?.ratings && ratingWrites.current.size === 0) setRatingsByKey(res.ratings);
    } catch (_) {}
  }, []);

  const toggleWatched = useCallback(async (item, jellyfinItemId) => {
    const tmdbId = Number(item.id);
    if (!Number.isSafeInteger(tmdbId) || tmdbId <= 0) return;
    const key = ratingKey(item);
    const removals = watchlistRemovals.current;
    if (removals.has(key)) return;
    const nextWatched = !watchedIds.has(tmdbId);
    const kind = item.mediaType === 'tv' || (!item.title && !!item.name) ? 'tv' : 'movie';
    setWatchedIds((prev) => {
      const next = new Set(prev);
      if (nextWatched) next.add(tmdbId);
      else next.delete(tmdbId);
      return next;
    });
    if (nextWatched) {
      removals.add(key);
      ++watchlistRequest.current;
      setWatchlist((prev) => prev.filter((row) => ratingKey(row) !== key));
    }
    try {
      const result = await window.kunaAPI.history?.setWatched({
        tmdbId,
        mediaType: kind,
        title: item.title || item.name || '',
        watched: nextWatched,
        itemId: jellyfinItemId || null,
      });
      if (!result?.ok) throw new Error('Couldn’t update watched status');
      if (jellyfinItemId) refreshLibrary();
    } catch (_) {
      if (watchlistRemovals.current !== removals) return;
      removals.delete(key);
      if (nextWatched) void refreshWatchlist();
      setWatchedIds((prev) => {
        const next = new Set(prev);
        if (nextWatched) next.delete(tmdbId);
        else next.add(tmdbId);
        return next;
      });
      return;
    }
    if (!nextWatched || watchlistRemovals.current !== removals) return;
    let shouldRefresh = false;
    try {
      await window.kunaAPI.seerr({ method: 'DELETE', path: `/api/v1/watchlist/${tmdbId}?mediaType=${kind}` });
    } catch (error) {
      shouldRefresh = seerrHttpStatus(error) !== 404;
    } finally {
      if (watchlistRemovals.current === removals) {
        ++watchlistRequest.current;
        removals.delete(key);
        if (shouldRefresh) void refreshWatchlist();
      }
    }
  }, [watchedIds, refreshLibrary, refreshWatchlist]);

  const lastRecRefreshAtRef = useRef(0);
  const recDebounceRef = useRef(null);

  const refreshRecommendations = useCallback(async ({ force = false } = {}) => {
    const now = Date.now();
    if (!force && now - lastRecRefreshAtRef.current < 10000) return;
    const request = ++recommendationRequest.current;
    try {
      const result = await window.kunaAPI.cinera?.recommendations();
      if (request !== recommendationRequest.current) return;
      if (result?.ok === false || !Array.isArray(result?.shelves)) return;
      lastRecRefreshAtRef.current = Date.now();
      setRecommendationShelves(result.shelves);
    } catch (_) {
      // Keep existing shelves visible on transient errors/timeouts.
    }
  }, []);

  const scheduleRecommendationsRefresh = useCallback(() => {
    if (recDebounceRef.current) clearTimeout(recDebounceRef.current);
    recDebounceRef.current = setTimeout(() => {
      recDebounceRef.current = null;
      void refreshRecommendations({ force: true });
    }, 350);
  }, [refreshRecommendations]);

  const setRating = useCallback(async (item, nextTier, { toggle = true } = {}) => {
    const tmdbId = Number(item.id);
    const key = ratingKey(item);
    if (!Number.isSafeInteger(tmdbId) || tmdbId <= 0 || ratingWrites.current.has(key)) return false;
    const mediaType = key.startsWith('tv-') ? 'tv' : 'movie';
    const prevTier = ratingsByKey[key] ?? null;
    if (!toggle && prevTier === nextTier) return true;
    const tier = prevTier === nextTier ? null : nextTier;
    const write = Symbol();
    ratingWrites.current.set(key, write);

    // Optimistic instant UI update (no freeze waiting on network) + immediately hide newly rated items from recommendations
    setRatingsByKey((previous) => {
      const next = { ...previous };
      if (tier === null) delete next[key];
      else next[key] = tier;
      return next;
    });
    if (tier !== null) {
      setRecommendationShelves((prev) =>
        prev
          .map((shelf) => ({
            ...shelf,
            items: (shelf.items || []).filter((entry) => !(Number(entry.tmdbId) === tmdbId && (entry.mediaType || 'movie') === mediaType)),
          }))
          .filter((shelf) => shelf.items.length > 0)
      );
    }

    try {
      const result = await window.kunaAPI.history?.setRating({
        tmdbId, mediaType, title: item.title || item.name || '', tier,
      });
      if (!result?.ok || ratingWrites.current.get(key) !== write) {
        if (ratingWrites.current.get(key) === write) {
          setRatingsByKey((previous) => {
            const next = { ...previous };
            if (prevTier === null) delete next[key];
            else next[key] = prevTier;
            return next;
          });
        }
        return false;
      }
      scheduleRecommendationsRefresh();
      return true;
    } catch (_) {
      if (ratingWrites.current.get(key) === write) {
        setRatingsByKey((previous) => {
          const next = { ...previous };
          if (prevTier === null) delete next[key];
          else next[key] = prevTier;
          return next;
        });
      }
      return false;
    } finally {
      if (ratingWrites.current.get(key) === write) {
        ++historyRequest.current;
        ratingWrites.current.delete(key);
      }
    }
  }, [ratingsByKey, scheduleRecommendationsRefresh]);

  useEffect(() => {
    if (!signedIn) return;
    refreshRecommendations({ force: true });
    const onFocus = () => refreshRecommendations();
    window.addEventListener('focus', onFocus);
    return () => {
      ++recommendationRequest.current;
      if (recDebounceRef.current) clearTimeout(recDebounceRef.current);
      window.removeEventListener('focus', onFocus);
    };
  }, [signedIn, cfg?.jellyfinToken, cfg?.activeRoute, refreshRecommendations]);

  useEffect(() => {
    if (!signedIn || !cfg) return;
    refreshDiscover();
    refreshLibrary(cfg.jellyfinUserId);
    refreshDownloads();
    refreshWatched();
  }, [signedIn, cfg?.jellyfinUserId, refreshDiscover, refreshLibrary, refreshDownloads, refreshWatched]);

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
      refreshWatched();
    };
    window.addEventListener('focus', onFocus);
    return () => {
      clearInterval(libTimer);
      clearInterval(discTimer);
      clearInterval(wlTimer);
      window.removeEventListener('focus', onFocus);
    };
  }, [signedIn, cfg?.jellyfinUserId, refreshLibrary, refreshDiscover, refreshDownloads, refreshWatchlist, refreshWatched]);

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
    ++libraryRequest.current;
    resumeRemovals.current = new Set();
    pendingDeleteIds.current = new Map();
    watchlistRemovals.current = new Set();
    ++watchlistRequest.current;
    setRemovingDownloadResumes(new Set());
    ++recommendationRequest.current;
    setRecommendationShelves([]);
    ++historyRequest.current;
    ratingWrites.current.clear();
    setRatingsByKey({});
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

  function libraryDetailItem(item) {
    const parent = item.Type === 'Episode' ? libShows.find((show) => show.Id === item.SeriesId) : item;
    const isDownload = item.Id === 'playnow';
    const id = Number(isDownload ? item.tmdbId : parent?.ProviderIds?.Tmdb || parent?.ProviderIds?.tmdb);
    if (!Number.isSafeInteger(id) || id <= 0) return null;
    const mediaType = (isDownload ? item.mediaType === 'tv' : parent.Type === 'Series') ? 'tv' : 'movie';
    const title = isDownload ? item.Name : parent.Name;
    return mediaType === 'tv' ? { id, mediaType, name: title } : { id, mediaType, title };
  }

  function openDetailsForLibraryItem(item) {
    const target = libraryDetailItem(item);
    if (target) setSelectedSeerrItem(target);
  }

  async function removeFromLibrary(target) {
    setConfirmDeleteItem(null);
    const pending = pendingDeleteIds.current;
    if (pending.has(target.Id)) return;
    const matches = (item) => matchesDeletion(item, target.Id);
    const snapshot = (rows) => rows.flatMap((item, index) => matches(item) ? [{ item, index }] : []);
    const removedMovies = snapshot(libMovies);
    const removedShows = snapshot(libShows);
    const removedResume = snapshot(continueWatching);
    const hide = (rows) => rows.filter((item) => !matches(item));
    pending.set(target.Id, Infinity);
    setLibMovies(hide);
    setLibShows(hide);
    setContinueWatching(hide);
    setSelectedSeries((item) => item && matches(item) ? null : item);
    libraryRef.current = {
      movies: hide(libraryRef.current.movies),
      shows: hide(libraryRef.current.shows),
    };

    try {
      const tmdbId = target.ProviderIds?.Tmdb || target.ProviderIds?.tmdb;
      const result = await window.kunaAPI.deleteFromLibrary({
        tmdbId: tmdbId ? Number(tmdbId) : null,
        mediaType: target.Type === 'Series' ? 'tv' : 'movie',
        title: target.Name,
      });
      const detail = result?.deleted?.arrError;
      if (!result?.ok || detail) throw new Error(detail || 'The server could not remove this title.');
      if (pendingDeleteIds.current !== pending) return;
      pending.set(target.Id, Date.now() + 15000);
      void refreshLibrary();
      void refreshDownloads();
    } catch (error) {
      if (pendingDeleteIds.current !== pending) return;
      pending.delete(target.Id);
      setLibMovies((rows) => restoreLibraryRows(rows, removedMovies));
      setLibShows((rows) => restoreLibraryRows(rows, removedShows));
      setContinueWatching((rows) => restoreLibraryRows(rows, removedResume));
      libraryRef.current = {
        movies: restoreLibraryRows(libraryRef.current.movies, removedMovies),
        shows: restoreLibraryRows(libraryRef.current.shows, removedShows),
      };
      setToast({ title: `Couldn’t remove ${target.Name}`, body: error?.message || 'Try again.', error: true });
    }
  }

  async function removeFromContinueWatching(item) {
    const isDownload = item.Id === 'playnow';
    const key = isDownload ? item.playNowHash : item.Id;
    const removals = resumeRemovals.current;
    if (!key || removals.has(key)) return;
    removals.add(key);
    if (isDownload) {
      setRemovingDownloadResumes((previous) => new Set(previous).add(key));
    } else {
      ++libraryRequest.current;
      setContinueWatching((previous) => previous.filter((row) => row.Id !== item.Id));
    }
    const detail = libraryDetailItem(item);
    try {
      const result = await window.kunaAPI.cinera.removeFromContinueWatching({
        itemId: item.Id,
        tmdbId: detail?.id,
        title: detail?.title || detail?.name || item.SeriesName || item.Name,
        hash: isDownload ? item.savedProgressHash || key : undefined,
      });
      if (!result?.ok) throw new Error();
      if (!isDownload && resumeRemovals.current === removals) void refreshDownloads();
    } catch (_) {
      if (resumeRemovals.current !== removals) return;
      if (!isDownload) {
        setContinueWatching((previous) =>
          previous.some((row) => row.Id === item.Id) ? previous : [...previous, item]);
      }
      setToast({ title: 'Couldn’t clear resume position', body: 'Try again.' });
    } finally {
      removals.delete(key);
      if (resumeRemovals.current === removals) {
        if (isDownload) {
          await refreshDownloads();
          setRemovingDownloadResumes((previous) => {
            const next = new Set(previous);
            next.delete(key);
            return next;
          });
        } else {
          void refreshLibrary();
        }
      }
    }
  }

  function findJellyfinMatch(seerrItem) {
    const tmdb = String(seerrItem.id);
    const isTV = seerrItem.mediaType === 'tv' || (!seerrItem.title && !!seerrItem.name);
    const pool = isTV ? libShows : libMovies;
    return pool.find((i) => i.ProviderIds?.Tmdb === tmdb || i.ProviderIds?.tmdb === tmdb);
  }

  return (
    <div className="app-shell">
      {/* Custom Windows Titlebar */}
      <div className="titlebar">
        <div className="titlebar-brand">
          <img src="./cinera-mark.png" alt="Cinera" style={{ width: 20, height: 20, objectFit: 'contain' }} />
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
        <SignInView
          loginForm={loginForm}
          setLoginForm={setLoginForm}
          loginBusy={loginBusy}
          loginErr={loginErr}
          handleSignIn={handleSignIn}
          showLoginAdvanced={showLoginAdvanced}
          setShowLoginAdvanced={setShowLoginAdvanced}
        />
      ) : (
        <div className="workspace">
          {/* Main Content */}
          <main className="content">
            {tab === 'discover' && (
              <DiscoverView
                activeDownloads={activeDownloads}
                onShowDownloads={() => setTab('downloads')}
                recommendationShelves={recommendationShelves}
                trending={trending}
                popMovies={popMovies}
                popTV={popTV}
                heroIdx={heroIdx}
                setHeroIdx={setHeroIdx}
                findJellyfinMatch={findJellyfinMatch}
                isInWatchlist={isInWatchlist}
                toggleWatchlist={toggleWatchlist}
                startPlayback={startPlayback}
                onSelect={setSelectedSeerrItem}
              />
            )}
            {tab === 'library' && (
              <LibraryView
                activeJellyfinURL={cfg?.activeJellyfinURL}
                continueWatching={continueWatching}
                libMovies={libMovies}
                libShows={libShows}
                libFilter={libFilter}
                setLibFilter={setLibFilter}
                activeDownloads={activeDownloads}
                findSavedPlayNowProgress={findSavedPlayNowProgress}
                startPlayback={startPlayback}
                openSeries={openSeries}
                scheduleHoverPrewarm={scheduleHoverPrewarm}
                onShowDownloads={() => setTab('downloads')}
                onConfirmDelete={setConfirmDeleteItem}
                canRate={(item) => libraryDetailItem(item) !== null}
                onDetails={openDetailsForLibraryItem}
                onRemoveResume={removeFromContinueWatching}
                removingDownloadResumes={removingDownloadResumes}
              />
            )}
            {tab === 'search' && (
              <SearchView
                searchQuery={searchQuery}
                setSearchQuery={setSearchQuery}
                searchResults={searchResults}
                onSelect={setSelectedSeerrItem}
              />
            )}
            {tab === 'watchlist' && (
              <WatchlistView watchlist={watchlist} onSelect={setSelectedSeerrItem} />
            )}
            {tab === 'downloads' && (
              <DownloadsView
                activeDownloads={activeDownloads}
                queuedRequests={queuedRequests}
                movingRequestIds={movingRequestIds}
                moveQueuedToWatchlist={moveQueuedToWatchlist}
                refreshDownloads={refreshDownloads}
                findSavedPlayNowProgress={findSavedPlayNowProgress}
                startPlayback={startPlayback}
              />
            )}
            {tab === 'settings' && cfg && (
              <SettingsView
                cfg={cfg}
                setCfg={setCfg}
                loginUsername={loginForm.username}
                handleSignOut={handleSignOut}
                onHistoryImported={refreshRecommendations}
                showSettingsAdvanced={showSettingsAdvanced}
                setShowSettingsAdvanced={setShowSettingsAdvanced}
              />
            )}
          </main>
        </div>
      )}

      {/* Seerr Request / Detail Modal */}
      {selectedSeerrItem && (
        <RequestModal
          key={`${selectedSeerrItem.mediaType || (!selectedSeerrItem.title && !!selectedSeerrItem.name ? 'tv' : 'movie')}-${selectedSeerrItem.id}`}
          item={selectedSeerrItem}
          jellyfinMatch={findJellyfinMatch(selectedSeerrItem)}
          profiles={(selectedSeerrItem.mediaType === 'tv' || (!selectedSeerrItem.title && !!selectedSeerrItem.name)) ? tvProfiles : movieProfiles}
          inWatchlist={isInWatchlist(selectedSeerrItem)}
          onToggleWatchlist={toggleWatchlist}
          isWatched={watchedIds.has(Number(selectedSeerrItem.id))}
          onToggleWatched={toggleWatched}
          rating={ratingsByKey[ratingKey(selectedSeerrItem)] || null}
          onRate={setRating}
          onPlay={(jfItem) => { setSelectedSeerrItem(null); startPlayback(jfItem); }}
          onRequested={onRequested}
          onSelectSimilar={setSelectedSeerrItem}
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
        <DownloadToast
          toast={toast}
          movingRequestIds={movingRequestIds}
          moveQueuedToWatchlist={moveQueuedToWatchlist}
          onDismiss={() => setToast(null)}
          onView={toast.error ? undefined : () => { setTab('downloads'); setToast(null); }}
        />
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
            className="btn-secondary"
            style={{ padding: '7px 13px', fontSize: 12.5, borderRadius: 999, display: 'flex', alignItems: 'center', gap: 5 }}
            onClick={() => {
              const sess = handoffRemote;
              const libMatch = [...libraryRef.current.movies, ...libraryRef.current.shows].find((m) => m.Id === sess.itemId);
              setHandoffRemote(null);
              setHandoffWarmURL(null);
              startPlayback({
                ...(libMatch || {}),
                Id: sess.itemId,
                Name: sess.title,
                SeriesName: sess.seriesName || undefined,
                MediaSources: libMatch?.MediaSources || (sess.mediaSourceId ? [{ Id: sess.mediaSourceId }] : undefined),
                handoffResumeSeconds: sess.positionSeconds,
                syncLeaderDeviceId: sess.deviceId,
                syncLeaderDeviceName: sess.deviceName,
              });
            }}
          >
            <RefreshCw size={12.5} /> Sync
          </button>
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
          onClick={() => setConfirmDeleteItem(null)}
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
                onClick={() => setConfirmDeleteItem(null)}
              >
                Cancel
              </button>
              <button
                className="btn-primary"
                style={{ background: '#dc2626', borderColor: '#ef4444' }}
                onClick={() => void removeFromLibrary(confirmDeleteItem)}
              >
                Remove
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
          onClose={(stopped) => {
            setPlayingItem(null);
            setNextEpisode(null);
            refreshLibrary();
            refreshDownloads();
            void Promise.resolve(stopped).finally(() => {
              refreshWatchlist();
              refreshWatched();
            });
          }}
        />
      )}
    </div>
  );
}
