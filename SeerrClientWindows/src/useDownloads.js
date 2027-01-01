import { useCallback, useEffect, useRef, useState } from 'react';
import {
  cleanDownloadTitle, filterPendingDownloads, filterQueuedRequests, hasDownloadHistory, matchesRequestedDownload,
} from './downloadHelpers.mjs';
import { seerrHttpStatus } from './seerrHttpStatus.js';

export default function useDownloads({ libraryRef, libraryLoadedRef, tmdbCacheRef, refreshWatchlist }) {
  const [activeDownloads, setActiveDownloads] = useState([]);
  const [queuedRequests, setQueuedRequests] = useState([]);
  const [pendingDownloads, setPendingDownloads] = useState([]);
  const activeRef = useRef([]);
  const burstsRef = useRef(new Map());
  const refreshingRef = useRef(false);
  const [movingRequestIds, setMovingRequestIds] = useState(() => new Set());
  const [toast, setToast] = useState(null);
  const notifiedStuckRef = useRef(new Set());
  const seenDownloadingRef = useRef(new Set());
  // Render on progress updates and let playback callbacks read the latest snapshot.
  const [, setPlayNowProgress] = useState({});
  const playNowProgressRef = useRef({});

  const refreshDownloads = useCallback(async () => {
    if (refreshingRef.current) return;
    refreshingRef.current = true;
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
          if (hasDownloadHistory(r.id, tmdbKey, knownInLibrary, completedTmdbSet, seenDownloadingRef.current)) {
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
            title: det?.title || det?.name || cleanDownloadTitle(pnMatch?.displayTitle || d.title),
            releaseTitle: d.title || pnMatch?.name,
            episode: d.episode,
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
        matchedHashes.add(pn.hash);
        const size = pn.size || 0;
        const progress = pn.progress || 0;
        const isDone = progress >= 0.999 || /UP$/i.test(pn.state || '');
        items.push({
          id: `pn-${pn.hash}`,
          tmdbId: null,
          mediaType: /s\d{1,2}e\d{1,2}/i.test(pn.name || '') ? 'tv' : 'movie',
          title: cleanDownloadTitle(pn.displayTitle || pn.name),
          releaseTitle: pn.name,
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
      activeRef.current = items;
      setActiveDownloads(items);
      setPendingDownloads((pending) => filterPendingDownloads(pending, items));
      for (const [key, { expected, timers }] of burstsRef.current) {
        if (expected.every((request) => items.some((item) => matchesRequestedDownload(request, item)))) {
          timers.forEach(clearTimeout);
          burstsRef.current.delete(key);
        }
      }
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
      const trulyQueued = filterQueuedRequests(hydratedQueued, [
        ...items.map((it) => it.title),
        ...torrents.map((t) => t.name),
        ...pnItems.map((p) => p.name),
        ...completedNames,
      ]);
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
    } catch (_) {
    } finally {
      refreshingRef.current = false;
    }
  }, [libraryRef, libraryLoadedRef, tmdbCacheRef]);

  const onRequested = useCallback(({ title, mediaType, tmdbId, episodes, posterPath }) => {
    const now = Date.now();
    const key = `${mediaType}-${tmdbId}`;
    const pending = (episodes || []).map((episode) => {
      const code = `S${String(episode.seasonNumber).padStart(2, '0')}E${String(episode.episodeNumber).padStart(2, '0')}`;
      return {
        id: `pending-${key}-${code}`, title: `${title} ${code}`, seriesTitle: title,
        episode, mediaType, tmdbId, posterPath, expiresAt: now + 45000, isPending: true,
      };
    });
    if (pending.length) {
      const ids = new Set(pending.map((entry) => entry.id));
      setPendingDownloads((previous) => filterPendingDownloads(
        [...previous.filter((entry) => !ids.has(entry.id)), ...pending], activeRef.current, now,
      ));
    }

    const expected = pending.length ? pending : [{ title, mediaType, tmdbId }];
    const burstKey = pending.length ? pending.map((entry) => entry.id).sort().join(',') : key;
    burstsRef.current.get(burstKey)?.timers.forEach(clearTimeout);
    const timers = [1500, 4000, 7000, 11000, 16000].map((delay, index, offsets) => setTimeout(() => {
      if (index === offsets.length - 1) burstsRef.current.delete(burstKey);
      refreshDownloads();
    }, delay));
    burstsRef.current.set(burstKey, { expected, timers });
  }, [refreshDownloads]);

  useEffect(() => {
    const bursts = burstsRef.current;
    return () => {
      for (const { timers } of bursts.values()) timers.forEach(clearTimeout);
      bursts.clear();
    };
  }, []);

  useEffect(() => {
    if (!pendingDownloads.length) return;
    const deadline = Math.min(...pendingDownloads.map((entry) => entry.expiresAt));
    const timer = setTimeout(() => {
      setPendingDownloads((pending) => filterPendingDownloads(pending, activeRef.current));
    }, Math.max(0, deadline - Date.now()));
    return () => clearTimeout(timer);
  }, [pendingDownloads]);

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

  return {
    activeDownloads, queuedRequests: [...pendingDownloads, ...queuedRequests], movingRequestIds, toast, setToast,
    refreshDownloads, onRequested, moveQueuedToWatchlist, findSavedPlayNowProgress,
  };
}
