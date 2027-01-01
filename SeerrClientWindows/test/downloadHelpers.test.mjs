import assert from 'node:assert/strict';
import test from 'node:test';
import {
  cleanDownloadTitle, filterPendingDownloads, filterQueuedRequests, formatPlayNowBuffer, hasDownloadHistory,
} from '../src/downloadHelpers.mjs';

test('cleans release titles and preserves the existing fallbacks', () => {
  assert.equal(
    cleanDownloadTitle('The.Iron.Giant.1999.Directors.Cut.REPACK.1080p.BluRay.5.1-LAMA'),
    'The Iron Giant',
  );
  assert.equal(cleanDownloadTitle('[Group] The_Iron_Giant.Directors.Cut.1080p'), 'The Iron Giant');
  assert.equal(cleanDownloadTitle('The Odyssey (2026) (2160p UHD BluRay REMUX)'), 'The Odyssey (2026)');
  assert.equal(cleanDownloadTitle('The Odyssey (2026) [ -: .1080p WEB-DL'), 'The Odyssey (2026)');
  assert.equal(
    cleanDownloadTitle('Snowfall S01E01 Pilot 1080p DSNP WEB-DL DDP5 1 H 264-Kitsune'),
    'Snowfall S01E01 Pilot',
  );
  assert.equal(cleanDownloadTitle('Ant-Man'), 'Ant-Man');
  assert.equal(cleanDownloadTitle('1080p'), '1080p');
  assert.equal(cleanDownloadTitle(), 'Downloading…');
});

test('suppresses queued requests already in the library, completed, or seen downloading', () => {
  const requestId = 42;
  const tmdbKey = 'movie-10386';
  const empty = new Set();
  const hasHistory = (...sets) => hasDownloadHistory(requestId, tmdbKey, ...sets);

  assert.equal(hasHistory(new Set([tmdbKey]), empty, empty), true);
  assert.equal(hasHistory(empty, new Set([tmdbKey]), empty), true);
  assert.equal(hasHistory(empty, empty, new Set([requestId])), true);
  assert.equal(hasHistory(empty, empty, new Set([tmdbKey])), true);
  assert.equal(hasHistory(empty, new Set(['tv-10386']), new Set([43])), false);
});

test('suppresses queued requests matching torrent or completed names during import', () => {
  const stillQueued = { title: 'The Incredibles' };
  const untitled = { title: '' };
  const queued = [
    { title: 'The Iron Giant' },
    { title: 'Pride & Prejudice' },
    stillQueued,
    untitled,
  ];
  const downloadTitles = ['The.Iron.Giant.1999.1080p.BluRay', 'Prejudice.Pride.2005.1080p'];
  assert.deepEqual(filterQueuedRequests(queued, downloadTitles), [stillQueued, untitled]);
});

test('keeps a pending episode until its torrent appears or its search expires', () => {
  const pending = {
    seriesTitle: 'Snowfall', tmdbId: 71694, mediaType: 'tv',
    episode: { seasonNumber: 1, episodeNumber: 1 }, expiresAt: 45000,
  };
  const downloads = [
    { mediaType: 'tv', tmdbId: 71694, releaseTitle: 'Snowfall.S01E02.1080p' },
    { mediaType: 'tv', releaseTitle: 'Snowfall Chronicles S01E01 1080p' },
    { mediaType: 'tv', releaseTitle: 'Snowfall.S01E11.1080p' },
  ];
  assert.deepEqual(filterPendingDownloads([pending], downloads, 44999), [pending]);
  assert.deepEqual(filterPendingDownloads([pending], downloads, 45000), []);
  assert.deepEqual(filterPendingDownloads([pending], [
    ...downloads, { mediaType: 'tv', releaseTitle: 'Snowfall_(2017)_S1E1_Pilot_1080p' },
  ], 10000), []);
  assert.deepEqual(filterPendingDownloads([pending], [
    { mediaType: 'tv', tmdbId: 71694, episode: { seasonNumber: 1, episodeNumber: 1 } },
  ], 10000), []);
});

test('formats contiguous start buffer progress and the estimate', () => {
  const pending = { readyThreshold: 0.242, progress: 0.61, contiguousProgress: 0.1234 };
  assert.deepEqual(formatPlayNowBuffer({ ...pending, secondsUntilReady: 95 }), {
    threshPct: 24,
    bufferLabel: ' · Start buffer 12.3% / 24% (~2m)',
  });
  assert.equal(
    formatPlayNowBuffer({ ...pending, secondsUntilReady: 5 }).bufferLabel,
    ' · Start buffer 12.3% / 24% (~1m)',
  );
  assert.equal(formatPlayNowBuffer({ readyThreshold: 0.24 }).bufferLabel, ' · Start buffer 0.0% / 24%');
});

test('hides the start buffer label once ready or when the threshold reaches 96%', () => {
  assert.deepEqual(formatPlayNowBuffer({ readyThreshold: 0.24, readyToStart: true }), {
    threshPct: 24,
    bufferLabel: '',
  });
  assert.deepEqual(formatPlayNowBuffer({ readyThreshold: 0.96 }), { threshPct: null, bufferLabel: '' });
  assert.deepEqual(formatPlayNowBuffer(), { threshPct: null, bufferLabel: '' });
});
