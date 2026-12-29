import assert from 'node:assert/strict';
import test from 'node:test';
import {
  cleanDownloadTitle, filterQueuedRequests, formatPlayNowBuffer, hasDownloadHistory,
} from '../src/downloadHelpers.mjs';

test('cleans release titles and preserves the existing fallbacks', () => {
  assert.equal(
    cleanDownloadTitle('The.Iron.Giant.1999.Directors.Cut.REPACK.1080p.BluRay.5.1-LAMA'),
    'The Iron Giant',
  );
  assert.equal(cleanDownloadTitle('[Group] The_Iron_Giant.Directors.Cut.1080p'), 'The Iron Giant');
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
