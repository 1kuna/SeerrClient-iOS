// Pure WebVTT parser and Jellyfin subtitle track helpers for Windows playback.

export function parseVttTimestamp(raw) {
  const cleaned = String(raw || '').trim().replace(',', '.');
  const parts = cleaned.split(':');
  if (parts.length === 3) {
    const h = Number(parts[0]);
    const m = Number(parts[1]);
    const s = Number(parts[2]);
    return Number.isFinite(h) && Number.isFinite(m) && Number.isFinite(s)
      ? h * 3600 + m * 60 + s
      : null;
  }
  if (parts.length === 2) {
    const m = Number(parts[0]);
    const s = Number(parts[1]);
    return Number.isFinite(m) && Number.isFinite(s) ? m * 60 + s : null;
  }
  return null;
}

export function stripVttTags(text) {
  return String(text || '')
    .replace(/<[^>]+>/g, '')
    .replace(/\{\\[^}]*\}/g, '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .trim();
}

export function parseVTT(raw) {
  if (!raw) return [];
  const normalized = String(raw).replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const blocks = normalized.split(/\n{2,}/);
  const cues = [];
  for (const block of blocks) {
    const lines = block.split('\n').map((l) => l.trim()).filter(Boolean);
    const arrowIdx = lines.findIndex((l) => l.includes('-->'));
    if (arrowIdx === -1) continue;
    const [startPart, rest] = lines[arrowIdx].split('-->');
    const endPart = (rest || '').trim().split(/\s+/)[0];
    const start = parseVttTimestamp(startPart);
    const end = parseVttTimestamp(endPart);
    if (start == null || end == null || end <= start) continue;
    const text = lines
      .slice(arrowIdx + 1)
      .map(stripVttTags)
      .filter(Boolean)
      .join('\n');
    if (text) cues.push({ start, end, text });
  }
  cues.sort((a, b) => a.start - b.start);
  return cues;
}

export function findActiveCueText(cues, timeSeconds) {
  if (!cues?.length || !Number.isFinite(timeSeconds)) return '';
  const active = [];
  for (let i = 0; i < cues.length; i += 1) {
    const c = cues[i];
    if (timeSeconds >= c.start && timeSeconds <= c.end) {
      active.push(c.text);
    } else if (c.start > timeSeconds + 1) {
      break;
    }
  }
  return active.join('\n');
}

function cleanSubtitleLabel(stream) {
  const raw = stream.DisplayTitle || stream.Language || `Track ${stream.Index}`;
  const stripped = raw
    .replace(/\s*-\s*(SUBRIP|SRT|MOV_TEXT|ASS|SSA|WEBVTT|VTT)\b/gi, '')
    .replace(/\s*-\s*Default\b/gi, '')
    .replace(/\s*-\s*External\b/gi, '')
    .replace(/\s+/g, ' ')
    .trim();
  const base = stripped || raw;
  return stream.IsExternal ? base : `${base} (Embedded)`;
}

export function buildSubtitleTracks(mediaStreams, itemId, resolved) {
  if (!Array.isArray(mediaStreams) || !resolved?.streamURL || !itemId) return [];
  const base = resolved.streamURL.split('/videos/')[0].split('/Videos/')[0];
  let apiKey = '';
  try {
    const u = new URL(resolved.streamURL);
    apiKey = u.searchParams.get('ApiKey') || u.searchParams.get('api_key') || '';
  } catch (_) {}
  const mediaSourceId = resolved.mediaSourceId || itemId;
  const qs = apiKey ? `?api_key=${encodeURIComponent(apiKey)}` : '';

  return mediaStreams
    .filter((s) => s && s.Type === 'Subtitle' && s.IsTextSubtitleStream)
    .sort((a, b) => {
      // External .srt/.vtt tracks serve instantly (<100ms); embedded mov_text tracks can take 10-30s on NAS
      const extDiff = (b.IsExternal ? 1 : 0) - (a.IsExternal ? 1 : 0);
      if (extDiff !== 0) return extDiff;
      const engA = /^en/i.test(a.Language || '') ? 1 : 0;
      const engB = /^en/i.test(b.Language || '') ? 1 : 0;
      if (engB !== engA) return engB - engA;
      return (a.Index ?? 0) - (b.Index ?? 0);
    })
    .map((s) => ({
      index: s.Index,
      label: cleanSubtitleLabel(s),
      lang: (s.Language || 'en').slice(0, 2),
      isExternal: !!s.IsExternal,
      url: `${base}/Videos/${itemId}/${mediaSourceId}/Subtitles/${s.Index}/0/Stream.vtt${qs}`,
    }));
}
