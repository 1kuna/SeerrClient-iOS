export function cleanDownloadTitle(raw) {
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

export function formatPlayNowBuffer(pn) {
  const threshPct = pn && pn.readyThreshold < 0.96 ? Math.round(pn.readyThreshold * 100) : null;
  if (threshPct == null || pn?.readyToStart) return { threshPct, bufferLabel: '' };

  const progress = ((pn.contiguousProgress || 0) * 100).toFixed(1);
  const eta = pn.secondsUntilReady ? ` (~${Math.max(1, Math.round(pn.secondsUntilReady / 60))}m)` : '';
  return { threshPct, bufferLabel: ` · Start buffer ${progress}% / ${threshPct}%${eta}` };
}
