// Pure live-sync drift correction math for Sync Follower playback.

export function computeSyncCorrection({ leaderPosition, leaderIsPlaying, localPosition, localIsPlaying }) {
  if (!Number.isFinite(leaderPosition) || !Number.isFinite(localPosition)) {
    return leaderIsPlaying ? { action: 'play', seekTo: null, rate: 1.0 } : { action: 'pause', seekTo: null };
  }
  if (!leaderIsPlaying) {
    const needsSeek = Math.abs(localPosition - leaderPosition) > 0.45;
    return { action: 'pause', seekTo: needsSeek ? Math.max(0, leaderPosition) : null };
  }
  const drift = leaderPosition - localPosition;
  if (!localIsPlaying) {
    const needsSeek = Math.abs(drift) > 0.5;
    return { action: 'play', seekTo: needsSeek ? Math.max(0, leaderPosition) : null, rate: 1.0 };
  }
  if (Math.abs(drift) > 1.8) {
    return { action: 'play', seekTo: Math.max(0, leaderPosition), rate: 1.0 };
  }
  if (Math.abs(drift) >= 0.3) {
    return { action: 'play', seekTo: null, rate: drift > 0 ? 1.05 : 0.95 };
  }
  return { action: 'play', seekTo: null, rate: 1.0 };
}
