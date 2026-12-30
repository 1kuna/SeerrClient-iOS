import Hls from 'hls.js';
import { buildSubtitleTracks } from './vttParser.mjs';

export default function startPlaybackStream({
  item, volume, videoRef, hlsRef, sessionRef, stoppedRef, lastTimeRef,
  bumpControls, reportStopped, onClose, setStatus, setBuffering, setErrorMsg, setSubtitleTracks,
}) {
  let cancelled = false;
  let progressTimer = null;
  let handoffTimer = null;
  let directFallbackTimer = null;
  let audioCheckTimer = null;
  let directFallbackTriggered = false;
  let cleanupDirectListeners = null;

  async function boot(forceTranscode = false) {
    if (directFallbackTimer) { clearTimeout(directFallbackTimer); directFallbackTimer = null; }
    if (audioCheckTimer) { clearTimeout(audioCheckTimer); audioCheckTimer = null; }
    if (cleanupDirectListeners) { cleanupDirectListeners(); cleanupDirectListeners = null; }
    if (progressTimer) { clearInterval(progressTimer); progressTimer = null; }
    if (handoffTimer) { clearInterval(handoffTimer); handoffTimer = null; }
    try {
      let resolved;
      if (item.directHLSURL) {
        resolved = { streamURL: item.directHLSURL, isHLS: true, playSessionId: null, mediaSourceId: null };
      } else if (item.prewarmedPlayback && !forceTranscode) {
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

      const liveResume = (forceTranscode && Number.isFinite(lastTimeRef.current) && lastTimeRef.current > 1)
        ? lastTimeRef.current
        : null;
      const explicitResume = typeof item.handoffResumeSeconds === 'number' && item.handoffResumeSeconds > 1 ? item.handoffResumeSeconds : null;
      const resumeSeconds = liveResume ?? explicitResume ?? ((item.UserData?.PlaybackPositionTicks || 0) / 10_000_000);
      const hasResume = liveResume != null || explicitResume != null || (resumeSeconds > 15 && (item.UserData?.PlayedPercentage || 0) < 96);
      let initialSeekApplied = false;

      const triggerDirectFallback = () => {
        if (cancelled || directFallbackTriggered || forceTranscode || item.directHLSURL) return;
        directFallbackTriggered = true;
        if (cleanupDirectListeners) { cleanupDirectListeners(); cleanupDirectListeners = null; }
        if (directFallbackTimer) { clearTimeout(directFallbackTimer); directFallbackTimer = null; }
        if (audioCheckTimer) { clearTimeout(audioCheckTimer); audioCheckTimer = null; }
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
        progressTimer = setInterval(() => {
          if (!video || !Number.isFinite(video.currentTime) || video.currentTime <= 5) return;
          window.kunaAPI.savePlayNowProgress?.({
            hash: item.playNowHash || '',
            tmdbId: item.tmdbId || null,
            title: item.Name || '',
            positionSeconds: video.currentTime,
            durationSeconds: item.durationSeconds || video.duration || 0,
          }).catch(() => {});
        }, 10000);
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
        if (!video || !Number.isFinite(video.currentTime) || video.currentTime <= 0) return;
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

      // Live 2s Handoff heartbeat + automatic pause when another device takes over
      let firstBeat = true;
      const sendBeat = async () => {
        if (cancelled || stoppedRef.current) return;
        const pos = (video && Number.isFinite(video.currentTime) && video.currentTime > 0)
          ? video.currentTime
          : (lastTimeRef.current || resumeSeconds || 0);
        const dur = video && Number.isFinite(video.duration) ? video.duration : 0;
        const res = await window.kunaAPI.handoff.heartbeat({
          itemId: item.Id,
          mediaSourceId: resolved.mediaSourceId,
          title: item.Name || 'Playing',
          seriesName: item.SeriesName || null,
          positionSeconds: pos,
          durationSeconds: dur,
          isPlaying: video ? !video.paused : true,
          streamURL: resolved.streamURL,
          streamCodec: 'h264',
          force: firstBeat,
        }).catch(() => ({ shouldPause: false }));
        firstBeat = false;
        if (res?.shouldPause && !cancelled) {
          if (video) video.pause();
          await reportStopped(!!res.preserveEncoding);
          if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
          onClose();
        }
      };
      sendBeat();
      handoffTimer = setInterval(sendBeat, 2000);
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
  };
}
