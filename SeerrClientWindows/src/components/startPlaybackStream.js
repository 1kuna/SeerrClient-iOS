import Hls from 'hls.js';
import { buildSubtitleTracks } from './vttParser.mjs';
import { computeSyncCorrection } from './syncHelpers.mjs';

function playbackIdentity(item, playbackId) {
  const isTV = item.Type === 'Episode' || item.Type === 'Series';
  return {
    itemId: item.Id,
    playSessionId: playbackId,
    title: item.Name || 'Playing',
    seriesName: item.SeriesName || null,
    mediaType: isTV ? 'tv' : 'movie',
    tmdbId: item.Type === 'Episode' ? null : item.ProviderIds?.Tmdb || item.ProviderIds?.tmdb || null,
  };
}

export function reportCompletion(item, playbackId, positionSeconds, durationSeconds) {
  if (!Number.isFinite(durationSeconds) || durationSeconds <= 60 || positionSeconds / durationSeconds < 0.85) return;
  return window.kunaAPI.handoff.heartbeat({
    ...playbackIdentity(item, playbackId),
    positionSeconds,
    durationSeconds,
    completionOnly: true,
  }).catch(() => {});
}

export default function startPlaybackStream({
  item, playbackId, volume, videoRef, hlsRef, sessionRef, stoppedRef, lastTimeRef,
  handoffPausedRef, resumeHeartbeatRef, onHandedOff, onSyncStatus,
  bumpControls, reportStopped, onClose, setStatus, setBuffering, setErrorMsg, setSubtitleTracks,
}) {
  let cancelled = false;
  let progressTimer = null;
  let handoffTimer = null;
  let directFallbackTimer = null;
  let audioCheckTimer = null;
  let directRetryUsed = false;
  let directFallbackTriggered = false;
  let cleanupDirectListeners = null;
  let cleanupHeartbeatEvents = null;
  const isSyncFollower = !!item.syncLeaderDeviceId;

  async function boot(forceTranscode = false) {
    if (directFallbackTimer) { clearTimeout(directFallbackTimer); directFallbackTimer = null; }
    if (audioCheckTimer) { clearTimeout(audioCheckTimer); audioCheckTimer = null; }
    if (cleanupDirectListeners) { cleanupDirectListeners(); cleanupDirectListeners = null; }
    if (cleanupHeartbeatEvents) { cleanupHeartbeatEvents(); cleanupHeartbeatEvents = null; }
    if (progressTimer) { clearInterval(progressTimer); progressTimer = null; }
    if (handoffTimer) { clearInterval(handoffTimer); handoffTimer = null; }
    try {
      let resolved;
      if (item.directHLSURL) {
        resolved = { streamURL: item.directHLSURL, isHLS: true, playSessionId: null, mediaSourceId: null };
      } else if (item.prewarmedPlayback && !forceTranscode && !isSyncFollower) {
        resolved = item.prewarmedPlayback;
      } else {
        const mediaSourceId = item.MediaSources?.[0]?.Id || item.Id;
        resolved = await window.kunaAPI.resolvePlayback({
          itemId: item.Id,
          mediaSourceId,
          forceTranscode,
        });
      }
      if (cancelled) return;
      sessionRef.current = resolved;

      // Discover WebVTT text subtitle tracks (prefer external .srt/.vtt over slow embedded extraction)
      if (!item.directHLSURL) {
        const streams = (resolved.mediaStreams && resolved.mediaStreams.length > 0)
          ? resolved.mediaStreams
          : (item.MediaSources?.[0]?.MediaStreams || []);
        setSubtitleTracks(buildSubtitleTracks(streams, item.Id, resolved));
      }

      const video = videoRef.current;
      if (!video) return;
      video.volume = volume;

      const liveResume = ((forceTranscode || directRetryUsed) && Number.isFinite(lastTimeRef.current) && lastTimeRef.current > 1)
        ? lastTimeRef.current
        : null;
      const explicitResume = typeof item.handoffResumeSeconds === 'number' && item.handoffResumeSeconds > 1 ? item.handoffResumeSeconds : null;
      const resumeSeconds = liveResume ?? explicitResume ?? ((item.UserData?.PlaybackPositionTicks || 0) / 10_000_000);
      const hasResume = liveResume != null || explicitResume != null || (resumeSeconds > 15 && (item.UserData?.PlayedPercentage || 0) < 96);
      let initialSeekApplied = false;

      const triggerDirectFallback = () => {
        if (cancelled || directFallbackTriggered || forceTranscode || item.directHLSURL) return;
        if (cleanupDirectListeners) { cleanupDirectListeners(); cleanupDirectListeners = null; }
        if (directFallbackTimer) { clearTimeout(directFallbackTimer); directFallbackTimer = null; }
        if (audioCheckTimer) { clearTimeout(audioCheckTimer); audioCheckTimer = null; }
        // If Direct Play already decoded fine mid-movie, retry Direct Play once before downgrading to HLS
        if (!directRetryUsed && Number.isFinite(lastTimeRef.current) && lastTimeRef.current > 15) {
          directRetryUsed = true;
          video.removeAttribute('src');
          video.load();
          boot(false);
          return;
        }
        directFallbackTriggered = true;
        video.removeAttribute('src');
        video.load();
        boot(true);
      };

      const onReadyToPlay = () => {
        if (cancelled) return;
        if (!resolved.isHLS && !forceTranscode && video.readyState >= 2 && video.videoWidth === 0) {
          triggerDirectFallback();
          return;
        }
        setStatus('ready');
        if (!resolved.isHLS && hasResume && !initialSeekApplied) {
          initialSeekApplied = true;
          if (Math.abs((video.currentTime || 0) - resumeSeconds) > 2) {
            try { video.currentTime = resumeSeconds; } catch (_) {}
          }
        }
        video.play().catch(() => {});
        bumpControls();
      };

      if (resolved.isHLS && Hls.isSupported()) {
        const startPos = hasResume ? resumeSeconds : -1;
        const hls = new Hls({
          enableWorker: true,
          autoStartLoad: false,
          startFragPrefetch: false,
          maxBufferLength: 60,
          maxMaxBufferLength: 120,
          backBufferLength: 300,
          maxBufferHole: 0.5,
          startPosition: startPos,
        });
        hlsRef.current = hls;
        hls.loadSource(resolved.streamURL);
        hls.attachMedia(video);
        hls.on(Hls.Events.MANIFEST_PARSED, () => {
          // Start loading directly at resumeSeconds so Jellyfin NEVER spawns a throwaway FFmpeg at 00:00:00!
          hls.startLoad(startPos);
          onReadyToPlay();
        });
        let mediaRecoveries = 0;
        hls.on(Hls.Events.ERROR, (_, data) => {
          if (data.fatal) {
            if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
              hls.startLoad();
            } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR && mediaRecoveries < 2) {
              mediaRecoveries += 1;
              hls.recoverMediaError();
            } else {
              setErrorMsg(`Playback error: ${data.details || data.type}`);
              setStatus('error');
              setBuffering(false);
            }
          }
        });
      } else {
        // Direct Play: use #t= media fragment so Chromium skips downloading 00:00:00 GOP on resume!
        const fragURL = hasResume ? `${resolved.streamURL}#t=${resumeSeconds.toFixed(1)}` : resolved.streamURL;
        const onDirectErr = () => triggerDirectFallback();
        const onDirectData = () => {
          if (video.videoWidth === 0) {
            triggerDirectFallback();
          } else {
            setStatus('ready');
            setBuffering(false);
          }
        };
        video.addEventListener('loadedmetadata', onReadyToPlay);
        video.addEventListener('loadeddata', onDirectData);
        video.addEventListener('error', onDirectErr);
        cleanupDirectListeners = () => {
          video.removeEventListener('loadedmetadata', onReadyToPlay);
          video.removeEventListener('loadeddata', onDirectData);
          video.removeEventListener('error', onDirectErr);
        };
        video.src = fragURL;

        // Automatic fallback if hardware Direct Play fails to decode video or audio
        if (!forceTranscode && !item.directHLSURL) {
          directFallbackTimer = setTimeout(() => {
            if (!cancelled && video && (video.readyState < 2 || video.videoWidth === 0)) {
              triggerDirectFallback();
            }
          }, 4500);
          audioCheckTimer = setTimeout(() => {
            if (
              !cancelled && video && !video.paused && !video.muted && video.volume > 0 &&
              video.readyState >= 3 && typeof video.webkitAudioDecodedByteCount === 'number' &&
              video.webkitAudioDecodedByteCount === 0
            ) {
              triggerDirectFallback();
            }
          }, 3000);
        }
      }

      if (item.directHLSURL) {
        const saveProgress = () => {
          if (!video || stoppedRef.current || !Number.isFinite(video.currentTime) || video.currentTime <= 5) return;
          window.kunaAPI.savePlayNowProgress?.({
            hash: item.playNowHash || '',
            tmdbId: item.tmdbId || null,
            mediaType: item.mediaType || 'movie',
            sessionId: playbackId,
            title: item.Name || '',
            positionSeconds: video.currentTime,
            durationSeconds: item.durationSeconds || video.duration || 0,
          }).catch(() => {});
        };
        progressTimer = setInterval(saveProgress, 10000);
        video.addEventListener('ended', saveProgress);
        cleanupHeartbeatEvents = () => video.removeEventListener('ended', saveProgress);
        return;
      }

      if (isSyncFollower) {
        let lastSyncSeekAt = 0;
        const pollSync = async () => {
          if (cancelled || stoppedRef.current) return;
          const v = videoRef.current;
          if (!v) return;
          const t0 = Date.now();
          const res = await window.kunaAPI.handoff.current().catch(() => null);
          if (cancelled) return;
          const rttSec = Math.max(0, (Date.now() - t0) / 1000);
          const leader = res?.active;
          if (!leader || leader.itemId !== item.Id) {
            onSyncStatus?.({ ended: true, paused: true });
            if (!v.paused) v.pause();
            return;
          }
          onSyncStatus?.({ ended: false, paused: !leader.isPlaying });
          const targetPos = leader.isPlaying ? (leader.positionSeconds || 0) + rttSec / 2 : (leader.positionSeconds || 0);
          const localPos = v.currentTime || 0;
          const corr = computeSyncCorrection({
            leaderPosition: targetPos,
            leaderIsPlaying: !!leader.isPlaying,
            localPosition: localPos,
            localIsPlaying: !v.paused,
          });
          const now = Date.now();
          if (corr.action === 'pause') {
            if (!v.paused) v.pause();
            v.playbackRate = 1.0;
            if (corr.seekTo != null && now - lastSyncSeekAt > 1200) {
              lastSyncSeekAt = now;
              v.currentTime = corr.seekTo;
            }
          } else {
            if (corr.seekTo != null && now - lastSyncSeekAt > 2200) {
              lastSyncSeekAt = now;
              v.currentTime = corr.seekTo;
              v.playbackRate = 1.0;
              if (v.paused) v.play().catch(() => {});
            } else {
              if (v.paused) v.play().catch(() => {});
              if (Math.abs((v.playbackRate || 1) - corr.rate) > 0.01) {
                v.playbackRate = corr.rate;
              }
            }
          }
        };
        handoffTimer = setInterval(pollSync, 1000);
        return;
      }

      window.kunaAPI.jellyfin({
        method: 'POST',
        path: '/Sessions/Playing',
        body: {
          ItemId: item.Id,
          MediaSourceId: resolved.mediaSourceId,
          PlaySessionId: resolved.playSessionId,
          CanSeek: true,
          PlayMethod: resolved.isHLS ? 'Transcode' : 'DirectPlay',
        },
      }).catch(() => {});

      progressTimer = setInterval(() => {
        if (!video || handoffPausedRef?.current || !Number.isFinite(video.currentTime) || video.currentTime <= 0) return;
        window.kunaAPI.jellyfin({
          method: 'POST',
          path: '/Sessions/Playing/Progress',
          body: {
            ItemId: item.Id,
            MediaSourceId: resolved.mediaSourceId,
            PlaySessionId: resolved.playSessionId,
            PositionTicks: Math.floor(video.currentTime * 10_000_000),
            IsPaused: video.paused,
          },
        }).catch(() => {});
      }, 10000);

      // Live 1s Handoff heartbeat (+ immediate push on play/pause/seeked) so phone Sync stays tight
      // and phone Switch pauses the PC cleanly in place within <=1s.
      let firstBeat = true;
      let beatInFlight = false;
      const sendBeat = async (forceFlag = false) => {
        if (cancelled || stoppedRef.current || handoffPausedRef?.current || beatInFlight) return;
        beatInFlight = true;
        try {
          const pos = (video && Number.isFinite(video.currentTime) && video.currentTime > 0)
            ? video.currentTime
            : (lastTimeRef.current || resumeSeconds || 0);
          const dur = video && Number.isFinite(video.duration) ? video.duration : 0;
          const res = await window.kunaAPI.handoff.heartbeat({
            ...playbackIdentity(item, playbackId),
            mediaSourceId: resolved.mediaSourceId,
            positionSeconds: pos,
            durationSeconds: dur,
            isPlaying: video ? !video.paused : true,
            streamURL: resolved.streamURL,
            streamCodec: 'h264',
            force: forceFlag || firstBeat,
          }).catch(() => ({ shouldPause: false }));
          firstBeat = false;
          if (res?.shouldPause && !cancelled) {
            if (handoffPausedRef) handoffPausedRef.current = true;
            if (video) video.pause();
            if (handoffTimer) { clearInterval(handoffTimer); handoffTimer = null; }
            window.kunaAPI.jellyfin({
              method: 'POST',
              path: '/Sessions/Playing/Progress',
              body: {
                ItemId: item.Id,
                MediaSourceId: resolved.mediaSourceId,
                PlaySessionId: resolved.playSessionId,
                PositionTicks: Math.floor(pos * 10_000_000),
                IsPaused: true,
              },
            }).catch(() => {});
            onHandedOff?.(res.handedOffTo || 'another device');
          }
        } finally {
          beatInFlight = false;
        }
      };

      const startHeartbeatLoop = (forceNow = false) => {
        if (handoffTimer) clearInterval(handoffTimer);
        sendBeat(forceNow);
        handoffTimer = setInterval(() => sendBeat(false), 1000);
      };

      if (resumeHeartbeatRef) {
        resumeHeartbeatRef.current = () => {
          if (handoffPausedRef) handoffPausedRef.current = false;
          startHeartbeatLoop(true);
        };
      }

      const onImmediateState = () => {
        if (!handoffPausedRef?.current) sendBeat(false);
      };
      const onEnded = () => {
        if (!handoffPausedRef?.current && !stoppedRef.current) {
          void reportCompletion(item, playbackId, video.currentTime, video.duration);
        }
      };
      video.addEventListener('ended', onEnded);
      video.addEventListener('play', onImmediateState);
      video.addEventListener('pause', onImmediateState);
      video.addEventListener('seeked', onImmediateState);
      cleanupHeartbeatEvents = () => {
        video.removeEventListener('ended', onEnded);
        video.removeEventListener('play', onImmediateState);
        video.removeEventListener('pause', onImmediateState);
        video.removeEventListener('seeked', onImmediateState);
      };

      startHeartbeatLoop(true);
    } catch (err) {
      if (!cancelled) {
        setErrorMsg(err.message || 'Unable to start playback');
        setStatus('error');
        setBuffering(false);
      }
    }
  }

  boot();

  return () => {
    cancelled = true;
    if (progressTimer) clearInterval(progressTimer);
    if (handoffTimer) clearInterval(handoffTimer);
    if (directFallbackTimer) clearTimeout(directFallbackTimer);
    if (audioCheckTimer) clearTimeout(audioCheckTimer);
    if (cleanupDirectListeners) cleanupDirectListeners();
    if (cleanupHeartbeatEvents) cleanupHeartbeatEvents();
    if (resumeHeartbeatRef) resumeHeartbeatRef.current = null;
  };
}
