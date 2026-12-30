import assert from 'node:assert/strict';
import test from 'node:test';
import { computeSyncCorrection } from '../src/components/syncHelpers.mjs';

test('keeps rate at 1.0 when synced within 0.3s', () => {
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 120.2, leaderIsPlaying: true, localPosition: 120.0, localIsPlaying: true }),
    { action: 'play', seekTo: null, rate: 1.0 }
  );
});

test('nudges playbackRate smoothly for small drift (0.3s to 1.8s)', () => {
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 121.0, leaderIsPlaying: true, localPosition: 120.0, localIsPlaying: true }),
    { action: 'play', seekTo: null, rate: 1.05 }
  );
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 119.1, leaderIsPlaying: true, localPosition: 120.0, localIsPlaying: true }),
    { action: 'play', seekTo: null, rate: 0.95 }
  );
});

test('issues an exact seek when leader skips more than 1.8s away', () => {
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 185.4, leaderIsPlaying: true, localPosition: 120.0, localIsPlaying: true }),
    { action: 'play', seekTo: 185.4, rate: 1.0 }
  );
});

test('pauses and aligns when leader pauses', () => {
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 120.0, leaderIsPlaying: false, localPosition: 121.2, localIsPlaying: true }),
    { action: 'pause', seekTo: 120.0 }
  );
  assert.deepEqual(
    computeSyncCorrection({ leaderPosition: 120.0, leaderIsPlaying: false, localPosition: 120.1, localIsPlaying: false }),
    { action: 'pause', seekTo: null }
  );
});
