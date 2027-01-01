export function cleanDownloadTitle(raw) {
  if (!raw) return 'Downloading…';
  const cleaned = raw
    .replace(/\[[^\]]*\]/g, ' ')
    .replace(/[._]+/g, ' ')
    .replace(/\b((19|20)\d{2}\b(?!\s*\)).*|director'?s?\s*cut\b.*|extended(\s+edition|\s+cut)?\b.*|unrated\b.*|theatrical\b.*|special\s+edition\b.*|remastered\b.*|repack\b.*|proper\b.*|2160p\b.*|1080p\b.*|720p\b.*|480p\b.*|4K\b.*|UHD\b.*|WEB[- ]?DL\b.*|WEBRip\b.*|Blu[- ]?Ray\b.*|BDRip\b.*|REMUX\b.*|HDR10?\+?\b.*|DV\b.*|DoVi\b.*|HEVC\b.*|x265\b.*|x264\b.*|H\s?265\b.*|H\s?264\b.*|10bit\b.*|AAC\b.*|DDP?\s?5\s?1\b.*|5\s+1\b.*|Atmos\b.*|TrueHD\b.*|YTS\b.*|YIFY\b.*|RARBG\b.*)/gi, '')
    .replace(/\(\s*\)/g, '')
    .replace(/\s+-\s*[A-Za-z0-9]+$/g, '')
    .replace(/\s+/g, ' ')
    .replace(/[\s(\[–—:.\-]+$/, '')
    .trim();
  return cleaned || raw;
}

export function hasDownloadHistory(requestId, tmdbKey, knownInLibrary, completedTmdbSet, seenDownloading) {
  return knownInLibrary.has(tmdbKey) ||
    completedTmdbSet.has(tmdbKey) ||
    seenDownloading.has(requestId) ||
    seenDownloading.has(tmdbKey);
}

const normWords = (s) => (s || '')
  .toLowerCase()
  .replace(/&/g, ' ')
  .replace(/[^a-z0-9]+/g, ' ')
  .trim()
  .split(/\s+/)
  .filter((w) => w && w !== 'and' && w !== 'the');

export function filterQueuedRequests(queued, downloadTitles) {
  const knownTitles = downloadTitles.map((title) => normWords(title).join(' ')).filter(Boolean);

  return queued.filter((q) => {
    const words = normWords(q.title);
    if (words.length === 0) return true;
    const needle = words.join(' ');
    return !knownTitles.some((hay) => hay.includes(needle) || words.every((w) => hay.includes(w)));
  });
}

const normalizeTitle = (title) => (title || '').toLowerCase()
  .replace(/[^\p{L}\p{N}]+/gu, ' ').trim();

export function matchesRequestedDownload(request, download) {
  if (download.mediaType !== request.mediaType) return false;
  if (download.tmdbId != null && download.tmdbId !== request.tmdbId) return false;
  if (!request.episode) {
    return download.tmdbId === request.tmdbId ||
      normalizeTitle(download.title) === normalizeTitle(request.title);
  }

  const releaseTitle = (download.releaseTitle || '').replaceAll('_', ' ');
  const release = releaseTitle.match(/\bs(\d{1,2})e(\d{1,2})(?!\d)/i);
  const season = download.episode?.seasonNumber ?? Number(release?.[1]);
  const episode = download.episode?.episodeNumber ?? Number(release?.[2]);
  if (season !== request.episode.seasonNumber || episode !== request.episode.episodeNumber) return false;
  const series = releaseTitle.slice(0, release?.index)
    .replace(/\s*\((?:19|20)\d{2}\)\W*$/, '');
  return download.tmdbId === request.tmdbId ||
    (release && normalizeTitle(series) === normalizeTitle(request.seriesTitle));
}

export function filterPendingDownloads(pending, active, now = Date.now()) {
  return pending.filter((request) => request.expiresAt > now &&
    !active.some((download) => matchesRequestedDownload(request, download)));
}

export function formatPlayNowBuffer(pn) {
  const threshPct = pn && pn.readyThreshold < 0.96 ? Math.round(pn.readyThreshold * 100) : null;
  if (threshPct == null || pn?.readyToStart) return { threshPct, bufferLabel: '' };

  const progress = ((pn.contiguousProgress || 0) * 100).toFixed(1);
  const eta = pn.secondsUntilReady ? ` (~${Math.max(1, Math.round(pn.secondsUntilReady / 60))}m)` : '';
  return { threshPct, bufferLabel: ` · Start buffer ${progress}% / ${threshPct}%${eta}` };
}

export function formatBytes(b) {
  if (!b || b <= 0) return '0 MB';
  const gb = b / 1e9;
  return gb >= 1 ? `${gb.toFixed(2)} GB` : `${(b / 1e6).toFixed(0)} MB`;
}

export function formatSpeed(bps) {
  if (!bps || bps < 1024) return null;
  const mb = bps / 1048576;
  return mb >= 1 ? `${mb.toFixed(1)} MB/s` : `${Math.round(bps / 1024)} KB/s`;
}

export function formatETA(sec) {
  if (!sec || !Number.isFinite(sec) || sec <= 0 || sec > 8640000) return null;
  const total = Math.round(sec);
  if (total < 60) return `${total}s left`;
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  return h > 0 ? `${h}h ${m}m left` : `${m}m left`;
}
