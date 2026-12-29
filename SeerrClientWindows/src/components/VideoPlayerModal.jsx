// src/components/VideoPlayerModal.jsx
// Clean custom pitch-black HLS/Direct player with auto-hiding glass controls,
// Intel QSV hardware-transcoded HEVC playback, resume, and 10s Jellyfin progress sync.

import React, { useEffect, useRef, useState } from 'react';
import Hls from 'hls.js';
import {
  ArrowLeft, X, Minus, Square, Play, Pause, RotateCcw, RotateCw,
  Volume2, VolumeX, Maximize, Minimize, Loader2, AlertTriangle, Subtitles, PictureInPicture2
} from 'lucide-react';

function fmtTime(sec) {
  if (!Number.isFinite(sec) || sec < 0) return '0:00';
  const s = Math.floor(sec);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = s % 60;
  if (h > 0) return `${h}:${String(m).padStart(2, '0')}:${String(r).padStart(2, '0')}`;
  return `${m}:${String(r).padStart(2, '0')}`;
}

export default function VideoPlayerModal({ item, nextEpisode = null, onPlayNext = null, onClose }) {
  const containerRef = useRef(null);
  const videoRef = useRef(null);
  const hlsRef = useRef(null);
  const sessionRef = useRef(null);
  const hideTimerRef = useRef(null);
  const stoppedRef = useRef(false);
  const lastTimeRef = useRef(0);
  const pendingSeekRef = useRef(null);
  const seekCommitTimerRef = useRef(null);
  const lastMousePosRef = useRef({ x: -1, y: -1 });

  const [status, setStatus] = useState('loading'); // loading | ready | error
  const [buffering, setBuffering] = useState(true);
  const [errorMsg, setErrorMsg] = useState('');
  const [paused, setPaused] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(() => (
    Number.isFinite(item.durationSeconds) && item.durationSeconds > 0 ? item.durationSeconds : 0
  ));
  const [bufferedEnd, setBufferedEnd] = useState(0);
  const [volume, setVolume] = useState(() => {
    const saved = parseFloat(localStorage.getItem('kuna_player_volume'));
    return Number.isFinite(saved) && saved >= 0 && saved <= 1 ? saved : 0.25;
  });
  const [muted, setMuted] = useState(false);
  const [isFullscreen, setIsFullscreen] = useState(false);
  const isFullscreenRef = useRef(false);
  const [controlsVisible, setControlsVisible] = useState(true);
  const [subtitleTracks, setSubtitleTracks] = useState([]);
  const [activeSubIndex, setActiveSubIndex] = useState(null);
  const [subMenuOpen, setSubMenuOpen] = useState(false);
  const [scrubHoverPct, setScrubHoverPct] = useState(null);
  const [isScrubbing, setIsScrubbing] = useState(false);
  const scrubBarRef = useRef(null);
  const [upNextDismissed, setUpNextDismissed] = useState(false);
  const [upNextCountdown, setUpNextCountdown] = useState(null);
  const upNextTriggeredRef = useRef(false);

  // Reset Up Next state when switching episodes
  useEffect(() => {
    setUpNextDismissed(false);
    setUpNextCountdown(null);
    upNextTriggeredRef.current = false;
    stoppedRef.current = false;
    lastTimeRef.current = 0;
  }, [item.Id]);

  // Determine Netflix-style Up Next trigger time: Credits/Outro chapter marker, or last 45s
  const upNextTriggerSec = (() => {
    if (!nextEpisode || !onPlayNext || !duration || duration < 120) return null;
    const chapters = item.Chapters || [];
    for (const ch of chapters) {
      const name = (ch.Name || '').toLowerCase();
      const startSec = (ch.StartPositionTicks || 0) / 10_000_000;
      if (startSec > duration * 0.7 && /credit|outro|end\b/i.test(name)) {
        return startSec;
      }
    }
    return Math.max(duration - 45, duration * 0.85);
  })();

  useEffect(() => {
    if (!nextEpisode || !onPlayNext || upNextDismissed || upNextTriggerSec == null || status !== 'ready') return;
    if (currentTime >= upNextTriggerSec && upNextCountdown == null && !upNextTriggeredRef.current) {
      setUpNextCountdown(10);
    }
  }, [currentTime, upNextTriggerSec, nextEpisode, onPlayNext, upNextDismissed, upNextCountdown, status]);

  useEffect(() => {
    if (upNextCountdown == null || upNextDismissed || paused) return;
    if (upNextCountdown <= 0) {
      if (!upNextTriggeredRef.current && nextEpisode && onPlayNext) {
        upNextTriggeredRef.current = true;
        reportStopped().finally(() => onPlayNext(nextEpisode));
      }
      return;
    }
    const t = setTimeout(() => setUpNextCountdown((c) => (c != null ? c - 1 : null)), 1000);
    return () => clearTimeout(t);
  }, [upNextCountdown, upNextDismissed, paused, nextEpisode, onPlayNext]);

  const bumpControls = () => {
    setControlsVisible(true);
    if (hideTimerRef.current) clearTimeout(hideTimerRef.current);
    hideTimerRef.current = setTimeout(() => {
      // Hiding a hovered control would send the next click through to the video.
      if (containerRef.current?.querySelector('button:hover, input:hover') ||
          scrubBarRef.current?.matches(':hover')) return;
      if (videoRef.current && !videoRef.current.paused) {
        setControlsVisible(false);
      }
    }, 2600);
  };

  useEffect(() => {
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

        // Discover external WebVTT text subtitle tracks (zero server burn-in)
        if (!item.directHLSURL) {
          const streams = item.MediaSources?.[0]?.MediaStreams || [];
          const textSubs = streams
            .filter((s) => s.Type === 'Subtitle' && s.IsTextSubtitleStream)
            .map((s) => ({
              index: s.Index,
              label: s.DisplayTitle || s.Language || `Track ${s.Index}`,
              lang: (s.Language || 'en').slice(0, 2),
              url: `${resolved.streamURL.split('/videos/')[0].split('/Videos/')[0]}/Videos/${item.Id}/${resolved.mediaSourceId}/Subtitles/${s.Index}/0/Stream.vtt`,
            }));
          setSubtitleTracks(textSubs);
        }

        const video = videoRef.current;
        if (!video) return;
        video.volume = volume;

        const explicitResume = typeof item.handoffResumeSeconds === 'number' && item.handoffResumeSeconds > 1 ? item.handoffResumeSeconds : null;
        const resumeSeconds = explicitResume ?? ((item.UserData?.PlaybackPositionTicks || 0) / 10_000_000);
        const hasResume = explicitResume != null || (resumeSeconds > 15 && (item.UserData?.PlayedPercentage || 0) < 96);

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
          if (!resolved.isHLS && hasResume && Math.abs((video.currentTime || 0) - resumeSeconds) > 2) {
            try { video.currentTime = resumeSeconds; } catch (_) {}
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

    const onFS = (fs) => {
      const active = typeof fs === 'boolean' ? fs : !!document.fullscreenElement;
      isFullscreenRef.current = active;
      setIsFullscreen(active);
      bumpControls();
    };
    window.kunaAPI.win.isFullScreen?.().then((fs) => {
      if (!cancelled) {
        isFullscreenRef.current = !!fs;
        setIsFullscreen(!!fs);
      }
    }).catch(() => {});
    const unsubNativeFS = window.kunaAPI.win.onFullscreenChange?.((fs) => onFS(fs));
    const unsubNativeCursor = window.kunaAPI.win.onCursorMove?.(() => bumpControls());
    document.addEventListener('fullscreenchange', onFS);

    const onPointerActivity = (e) => {
      const x = e.screenX ?? e.clientX ?? 0;
      const y = e.screenY ?? e.clientY ?? 0;
      const prev = lastMousePosRef.current;
      if (prev.x !== -1 && Math.abs(x - prev.x) + Math.abs(y - prev.y) < 2) return;
      lastMousePosRef.current = { x, y };
      bumpControls();
    };
    window.addEventListener('pointermove', onPointerActivity, true);
    window.addEventListener('mousemove', onPointerActivity, true);

    const onKeyDown = (e) => {
      const video = videoRef.current;
      if (e.key === 'Escape') {
        if (isFullscreenRef.current || document.fullscreenElement) {
          window.kunaAPI.win.setFullScreen?.(false).catch(() => {});
          if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
        } else {
          handleClose();
        }
        return;
      }
      if (!video) return;
      bumpControls();
      if (e.key === ' ') {
        e.preventDefault();
        video.paused ? video.play() : video.pause();
      } else if (e.key === 'ArrowRight') {
        skip(10);
      } else if (e.key === 'ArrowLeft') {
        skip(-10);
      } else if (e.key.toLowerCase() === 'f') {
        toggleFullscreen();
      } else if (e.key.toLowerCase() === 'm') {
        video.muted = !video.muted;
        setMuted(video.muted);
      }
    };
    window.addEventListener('keydown', onKeyDown);

    return () => {
      cancelled = true;
      if (progressTimer) clearInterval(progressTimer);
      if (handoffTimer) clearInterval(handoffTimer);
      if (directFallbackTimer) clearTimeout(directFallbackTimer);
      if (audioCheckTimer) clearTimeout(audioCheckTimer);
      if (cleanupDirectListeners) cleanupDirectListeners();
      if (seekCommitTimerRef.current) clearTimeout(seekCommitTimerRef.current);
      if (hideTimerRef.current) clearTimeout(hideTimerRef.current);
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('pointermove', onPointerActivity, true);
      window.removeEventListener('mousemove', onPointerActivity, true);
      document.removeEventListener('fullscreenchange', onFS);
      if (unsubNativeFS) unsubNativeFS();
      if (unsubNativeCursor) unsubNativeCursor();
      reportStopped();
      if (hlsRef.current) {
        hlsRef.current.destroy();
        hlsRef.current = null;
      }
    };
  }, [item.Id]);

  async function reportStopped(preserveEncoding = false) {
    if (stoppedRef.current) return;
    const sess = sessionRef.current;
    if (item.directHLSURL) {
      stoppedRef.current = true;
      const video = videoRef.current;
      const liveSecs = video && Number.isFinite(video.currentTime) && video.currentTime > 0 ? video.currentTime : 0;
      const secs = liveSecs || lastTimeRef.current || 0;
      if (secs > 5) {
        await window.kunaAPI.savePlayNowProgress?.({
          hash: item.playNowHash || '',
          tmdbId: item.tmdbId || null,
          title: item.Name || '',
          positionSeconds: secs,
          durationSeconds: item.durationSeconds || (video && Number.isFinite(video.duration) ? video.duration : 0),
        }).catch(() => {});
      }
      return;
    }
    if (!sess) return;
    stoppedRef.current = true;
    const video = videoRef.current;
    const liveSecs = video && Number.isFinite(video.currentTime) && video.currentTime > 0 ? video.currentTime : 0;
    const secs = liveSecs || lastTimeRef.current || 0;
    const reqs = preserveEncoding
      ? [
          // On Handoff, report paused progress instead of Stopped so Jellyfin keeps the hot HLS transcode alive for the new device!
          window.kunaAPI.jellyfin({
            method: 'POST',
            path: '/Sessions/Playing/Progress',
            body: {
              ItemId: item.Id,
              MediaSourceId: sess.mediaSourceId,
              PlaySessionId: sess.playSessionId,
              PositionTicks: Math.floor(secs * 10_000_000),
              IsPaused: true,
            },
          }).catch(() => {}),
        ]
      : [
          window.kunaAPI.jellyfin({
            method: 'POST',
            path: '/Sessions/Playing/Stopped',
            body: {
              ItemId: item.Id,
              MediaSourceId: sess.mediaSourceId,
              PlaySessionId: sess.playSessionId,
              PositionTicks: Math.floor(secs * 10_000_000),
            },
          }).catch(() => {}),
        ];
    if (!preserveEncoding) {
      reqs.push(window.kunaAPI.handoff.clear().catch(() => {}));
      if (sess.playSessionId && sess.deviceId) {
        reqs.push(
          window.kunaAPI.jellyfin({
            method: 'DELETE',
            path: `/Videos/ActiveEncodings?DeviceId=${encodeURIComponent(sess.deviceId)}&PlaySessionId=${encodeURIComponent(sess.playSessionId)}`,
          }).catch(() => {})
        );
      }
    }
    await Promise.all(reqs);
  }

  async function handleClose() {
    if (isFullscreenRef.current) {
      window.kunaAPI.win.setFullScreen?.(false).catch(() => {});
    }
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    // Await Jellyfin stop report (capped at 1.2s) so Continue Watching updates immediately on close
    await Promise.race([
      reportStopped(),
      new Promise((r) => setTimeout(r, 1200)),
    ]);
    onClose();
  }

  function togglePlay() {
    const v = videoRef.current;
    if (!v) return;
    v.paused ? v.play().catch(() => {}) : v.pause();
    bumpControls();
  }

  function skip(delta) {
    const v = videoRef.current;
    if (!v) return;
    const isDirect = !sessionRef.current?.isHLS;
    const base = pendingSeekRef.current != null ? pendingSeekRef.current : (v.currentTime || 0);
    const target = Math.max(0, Math.min(v.duration || Infinity, base + delta));
    setCurrentTime(target);
    bumpControls();

    // Direct Play MP4 uses instant HTTP byte-range seeking (no server FFmpeg!) -> jump immediately
    if (isDirect) {
      pendingSeekRef.current = null;
      v.currentTime = target;
      return;
    }

    pendingSeekRef.current = target;
    let isBuffered = false;
    try {
      for (let i = 0; i < v.buffered.length; i++) {
        if (target >= v.buffered.start(i) && target <= v.buffered.end(i)) {
          isBuffered = true;
          break;
        }
      }
    } catch (_) {}

    if (seekCommitTimerRef.current) clearTimeout(seekCommitTimerRef.current);
    if (isBuffered) {
      v.currentTime = target;
      pendingSeekRef.current = null;
    } else {
      // Coalesce rapid unbuffered HLS skips so Jellyfin only spawns 1 FFmpeg seek instead of N
      seekCommitTimerRef.current = setTimeout(() => {
        if (videoRef.current && pendingSeekRef.current != null) {
          videoRef.current.currentTime = pendingSeekRef.current;
          pendingSeekRef.current = null;
        }
      }, 220);
    }
  }

  function seekToClientX(clientX) {
    const bar = scrubBarRef.current;
    const v = videoRef.current;
    if (!bar || !v || !duration) return;
    const rect = bar.getBoundingClientRect();
    const frac = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
    const target = frac * duration;
    v.currentTime = target;
    setCurrentTime(target);
    bumpControls();
  }

  useEffect(() => {
    if (!isScrubbing) return;
    const onMove = (e) => {
      const bar = scrubBarRef.current;
      if (!bar || !duration) return;
      const rect = bar.getBoundingClientRect();
      const frac = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
      setScrubHoverPct(frac * 100);
      setCurrentTime(frac * duration);
      if (!sessionRef.current?.isHLS && videoRef.current) {
        videoRef.current.currentTime = frac * duration;
      }
    };
    const onUp = (e) => {
      seekToClientX(e.clientX);
      setIsScrubbing(false);
    };
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
    return () => {
      window.removeEventListener('mousemove', onMove);
      window.removeEventListener('mouseup', onUp);
    };
  }, [isScrubbing, duration]);

  function toggleFullscreen() {
    const next = !isFullscreenRef.current;
    if (window.kunaAPI.win.setFullScreen) {
      window.kunaAPI.win.setFullScreen(next).catch(() => {});
    } else if (document.fullscreenElement) {
      document.exitFullscreen().catch(() => {});
    } else {
      containerRef.current?.requestFullscreen?.().catch(() => {});
    }
    bumpControls();
  }

  function togglePiP() {
    const v = videoRef.current;
    if (!v) return;
    if (document.pictureInPictureElement) {
      document.exitPictureInPicture().catch(() => {});
    } else if (document.pictureInPictureEnabled) {
      v.requestPictureInPicture().catch(() => {});
    }
    bumpControls();
  }

  const pct = duration > 0 ? (currentTime / duration) * 100 : 0;
  const bufPct = duration > 0 ? (bufferedEnd / duration) * 100 : 0;
  const titleText = item.SeriesName ? `${item.SeriesName} · ${item.Name}` : item.Name;

  return (
    <div
      ref={containerRef}
      onPointerEnter={bumpControls}
      onPointerLeave={controlsVisible ? bumpControls : undefined}
      onMouseMove={bumpControls}
      onPointerMove={bumpControls}
      style={{
        position: 'fixed',
        inset: 0,
        zIndex: 100,
        background: '#000',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        cursor: controlsVisible ? 'default' : 'none',
        userSelect: 'none',
        WebkitAppRegion: 'no-drag',
      }}
    >
      <video
        ref={videoRef}
        playsInline
        crossOrigin="anonymous"
        onClick={togglePlay}
        onDoubleClick={toggleFullscreen}
        onPlay={() => { setPaused(false); setBuffering(false); }}
        onPause={() => { setPaused(true); setControlsVisible(true); }}
        onEnded={() => {
          if (nextEpisode && onPlayNext && !upNextDismissed && !upNextTriggeredRef.current) {
            upNextTriggeredRef.current = true;
            reportStopped().finally(() => onPlayNext(nextEpisode));
          }
        }}
        onWaiting={() => setBuffering(true)}
        onPlaying={() => setBuffering(false)}
        onCanPlay={() => setBuffering(false)}
        onTimeUpdate={(e) => {
          const v = e.currentTarget;
          const t = v.currentTime || 0;
          if (t > 0) lastTimeRef.current = t;
          setCurrentTime(t);
          if (v.buffered?.length > 0) {
            setBufferedEnd(v.buffered.end(v.buffered.length - 1));
          }
        }}
        onDurationChange={(e) => {
          const d = e.currentTarget.duration;
          const known = Number.isFinite(item.durationSeconds) && item.durationSeconds > 0 ? item.durationSeconds : 0;
          if (Number.isFinite(d) && d > 0) {
            setDuration(item.directHLSURL && known > 0 ? Math.max(known, d) : d);
          } else if (known > 0) {
            setDuration(known);
          }
        }}
        style={{
          width: '100%',
          height: '100%',
          objectFit: 'contain',
          background: '#000',
        }}
      >
        {activeSubIndex != null && (() => {
          const t = subtitleTracks.find((s) => s.index === activeSubIndex);
          return t ? <track key={t.index} kind="subtitles" src={t.url} srcLang={t.lang} label={t.label} default /> : null;
        })()}
      </video>

      {/* Top Gradient Overlay */}
      <div
        style={{
          position: 'absolute',
          top: 0,
          left: 0,
          right: 0,
          zIndex: 10,
          transform: 'translateZ(0)',
          padding: '20px 26px 42px',
          background: 'linear-gradient(to bottom, rgba(0,0,0,0.82), transparent)',
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 14,
          opacity: controlsVisible || status !== 'ready' || paused ? 1 : 0,
          visibility: controlsVisible || status !== 'ready' || paused ? 'visible' : 'hidden',
          pointerEvents: controlsVisible || status !== 'ready' || paused ? 'auto' : 'none',
          willChange: 'opacity, transform',
          transition: 'opacity 0.22s ease',
          WebkitAppRegion: isFullscreen ? 'no-drag' : 'drag',
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: 14, minWidth: 0 }}>
          <button
            onClick={handleClose}
            title="Back (Esc)"
            style={{
              width: 38,
              height: 38,
              borderRadius: '50%',
              border: '1px solid rgba(255,255,255,0.18)',
              background: 'rgba(255,255,255,0.1)',
              backdropFilter: 'blur(14px)',
              color: 'white',
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'center',
              cursor: 'pointer',
              WebkitAppRegion: 'no-drag',
            }}
          >
            <ArrowLeft size={18} />
          </button>
          <div style={{ fontSize: 17, fontWeight: 700, letterSpacing: '-0.01em', textShadow: '0 2px 10px rgba(0,0,0,0.7)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
            {titleText}
          </div>
        </div>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, WebkitAppRegion: 'no-drag' }}>
          {!isFullscreen && (
            <>
              <button
                onClick={() => window.kunaAPI.win.minimize()}
                title="Minimize Window"
                style={topIconBtnStyle}
              >
                <Minus size={16} />
              </button>
              <button
                onClick={() => window.kunaAPI.win.maximize()}
                title="Maximize / Restore Window"
                style={topIconBtnStyle}
              >
                <Square size={13} />
              </button>
            </>
          )}
          <button
            onClick={handleClose}
            title="Close Player (Esc)"
            style={topIconBtnStyle}
          >
            <X size={18} />
          </button>
        </div>
      </div>

      {/* Subtle Center Loading Spinner */}
      {(status === 'loading' || buffering) && status !== 'error' && (
        <div
          style={{
            position: 'absolute',
            pointerEvents: 'none',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
          }}
        >
          <Loader2 size={44} color="rgba(255,255,255,0.9)" className="spin" />
        </div>
      )}

      {/* Error State */}
      {status === 'error' && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            padding: 24,
            maxWidth: 440,
            textAlign: 'center',
            display: 'flex',
            flexDirection: 'column',
            alignItems: 'center',
            gap: 12,
          }}
        >
          <AlertTriangle size={30} color="#f59e0b" />
          <div style={{ fontWeight: 700 }}>Playback Error</div>
          <div style={{ fontSize: 13, color: 'var(--muted)' }}>{errorMsg}</div>
          <button className="btn-secondary" onClick={handleClose}>Close</button>
        </div>
      )}

      {/* Netflix-style Up Next Auto-Play Card */}
      {nextEpisode && onPlayNext && upNextCountdown != null && !upNextDismissed && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            right: 28,
            bottom: controlsVisible ? 124 : 32,
            zIndex: 20,
            width: 320,
            padding: 16,
            background: 'rgba(10, 14, 24, 0.92)',
            borderColor: 'rgba(255, 255, 255, 0.18)',
            boxShadow: '0 16px 40px rgba(0,0,0,0.65)',
            transition: 'bottom 0.22s ease',
          }}
        >
          <div style={{ fontSize: 11, fontWeight: 700, letterSpacing: '0.08em', textTransform: 'uppercase', color: '#93c5fd', marginBottom: 4 }}>
            Up Next · {upNextCountdown}s
          </div>
          <div style={{ fontSize: 15, fontWeight: 700, color: '#ffffff', lineHeight: 1.25 }}>
            {nextEpisode.ParentIndexNumber != null && nextEpisode.IndexNumber != null
              ? `S${String(nextEpisode.ParentIndexNumber).padStart(2, '0')}E${String(nextEpisode.IndexNumber).padStart(2, '0')} · `
              : ''}
            {nextEpisode.Name}
          </div>
          <div style={{ display: 'flex', gap: 8, marginTop: 12 }}>
            <button
              className="btn-hero-primary"
              style={{ flex: 1, justifyContent: 'center', padding: '8px 14px', fontSize: 13 }}
              onClick={() => {
                if (!upNextTriggeredRef.current) {
                  upNextTriggeredRef.current = true;
                  reportStopped().finally(() => onPlayNext(nextEpisode));
                }
              }}
            >
              <Play size={14} fill="currentColor" /> Play Next
            </button>
            <button
              className="btn-secondary"
              style={{ padding: '8px 12px', fontSize: 13 }}
              onClick={() => { setUpNextDismissed(true); setUpNextCountdown(null); }}
            >
              Cancel
            </button>
          </div>
        </div>
      )}

      {/* Bottom Controls Overlay */}
      <div
        style={{
          position: 'absolute',
          bottom: 0,
          left: 0,
          right: 0,
          zIndex: 10,
          transform: 'translateZ(0)',
          padding: '44px 28px 22px',
          background: 'linear-gradient(to top, rgba(0,0,0,0.88), transparent)',
          opacity: controlsVisible ? 1 : 0,
          visibility: controlsVisible ? 'visible' : 'hidden',
          pointerEvents: controlsVisible ? 'auto' : 'none',
          willChange: 'opacity, transform',
          transition: 'opacity 0.22s ease',
        }}
      >
        {/* Interactive Scrub Bar with Hover Preview & Click-Drag */}
        <div
          ref={scrubBarRef}
          onMouseDown={(e) => { setIsScrubbing(true); seekToClientX(e.clientX); }}
          onMouseMove={(e) => {
            const rect = e.currentTarget.getBoundingClientRect();
            const frac = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
            setScrubHoverPct(frac * 100);
          }}
          onMouseLeave={() => { if (!isScrubbing) setScrubHoverPct(null); }}
          style={{
            position: 'relative',
            height: 22,
            display: 'flex',
            alignItems: 'center',
            cursor: 'pointer',
            marginBottom: 8,
          }}
        >
          {scrubHoverPct != null && duration > 0 && (
            <div
              style={{
                position: 'absolute',
                bottom: 24,
                left: `${Math.max(4, Math.min(96, scrubHoverPct))}%`,
                transform: 'translateX(-50%)',
                padding: '3px 8px',
                borderRadius: 6,
                background: 'rgba(15, 23, 42, 0.92)',
                border: '1px solid rgba(255,255,255,0.16)',
                fontSize: 11.5,
                fontWeight: 600,
                fontVariantNumeric: 'tabular-nums',
                color: '#f8fafc',
                pointerEvents: 'none',
                whiteSpace: 'nowrap',
              }}
            >
              {fmtTime((scrubHoverPct / 100) * duration)}
            </div>
          )}
          <div
            style={{
              position: 'relative',
              width: '100%',
              height: scrubHoverPct != null || isScrubbing ? 6 : 4,
              borderRadius: 999,
              background: 'rgba(255,255,255,0.22)',
              transition: 'height 0.12s ease',
            }}
          >
            <div
              style={{
                position: 'absolute',
                inset: 0,
                width: `${Math.min(100, bufPct)}%`,
                background: 'rgba(255,255,255,0.32)',
                borderRadius: 999,
              }}
            />
            <div
              style={{
                position: 'absolute',
                inset: 0,
                width: `${Math.min(100, pct)}%`,
                background: 'linear-gradient(90deg, #3b82f6, #60a5fa)',
                borderRadius: 999,
              }}
            />
            {(scrubHoverPct != null || isScrubbing) && (
              <div
                style={{
                  position: 'absolute',
                  top: '50%',
                  left: `${Math.min(100, pct)}%`,
                  transform: 'translate(-50%, -50%)',
                  width: 14,
                  height: 14,
                  borderRadius: '50%',
                  background: '#ffffff',
                  boxShadow: '0 0 10px rgba(96, 165, 250, 0.9)',
                }}
              />
            )}
          </div>
        </div>

        {/* Control Row */}
        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 14 }}>
            <button onClick={togglePlay} style={ctrlBtnStyle} title={paused ? 'Play' : 'Pause'}>
              {paused ? <Play size={20} fill="white" /> : <Pause size={20} fill="white" />}
            </button>
            <button onClick={() => skip(-10)} style={ctrlBtnStyle} title="Back 10s">
              <RotateCcw size={18} />
            </button>
            <button onClick={() => skip(10)} style={ctrlBtnStyle} title="Forward 10s">
              <RotateCw size={18} />
            </button>

            <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginLeft: 4 }}>
              <button
                onClick={() => {
                  const v = videoRef.current;
                  if (!v) return;
                  v.muted = !v.muted;
                  setMuted(v.muted);
                }}
                style={ctrlBtnStyle}
                title={muted ? 'Unmute' : 'Mute'}
              >
                {muted || volume === 0 ? <VolumeX size={18} /> : <Volume2 size={18} />}
              </button>
              <input
                type="range"
                min="0"
                max="1"
                step="0.05"
                value={muted ? 0 : volume}
                onChange={(e) => {
                  const val = parseFloat(e.target.value);
                  setVolume(val);
                  setMuted(val === 0);
                  try { localStorage.setItem('kuna_player_volume', String(val)); } catch (_) {}
                  if (videoRef.current) {
                    videoRef.current.volume = val;
                    videoRef.current.muted = val === 0;
                  }
                }}
                style={{ width: 78, accentColor: '#60a5fa', cursor: 'pointer' }}
              />
            </div>

            <div style={{ fontSize: 13, color: 'rgba(255,255,255,0.82)', fontVariantNumeric: 'tabular-nums', marginLeft: 6 }}>
              {fmtTime(currentTime)} <span style={{ color: 'rgba(255,255,255,0.45)' }}>/ {fmtTime(duration)}</span>
            </div>
          </div>

          <div style={{ display: 'flex', alignItems: 'center', gap: 8, position: 'relative' }}>
            {subtitleTracks.length > 0 && (
              <>
                <button
                  onClick={() => setSubMenuOpen((o) => !o)}
                  style={{ ...ctrlBtnStyle, color: activeSubIndex != null ? '#60a5fa' : 'white' }}
                  title="Captions / Subtitles"
                >
                  <Subtitles size={19} />
                </button>
                {subMenuOpen && (
                  <div
                    className="glass-card"
                    style={{
                      position: 'absolute',
                      bottom: 46,
                      right: 40,
                      minWidth: 190,
                      maxHeight: 260,
                      overflowY: 'auto',
                      padding: 6,
                      background: 'rgba(15, 21, 35, 0.96)',
                      display: 'flex',
                      flexDirection: 'column',
                      gap: 2,
                    }}
                  >
                    <button
                      className={activeSubIndex == null ? 'btn-primary' : 'btn-secondary'}
                      style={{ padding: '6px 10px', fontSize: 12, justifyContent: 'flex-start' }}
                      onClick={() => { setActiveSubIndex(null); setSubMenuOpen(false); }}
                    >
                      Off
                    </button>
                    {subtitleTracks.map((t) => (
                      <button
                        key={t.index}
                        className={activeSubIndex === t.index ? 'btn-primary' : 'btn-secondary'}
                        style={{ padding: '6px 10px', fontSize: 12, justifyContent: 'flex-start' }}
                        onClick={() => { setActiveSubIndex(t.index); setSubMenuOpen(false); }}
                      >
                        {t.label}
                      </button>
                    ))}
                  </div>
                )}
              </>
            )}
            {document.pictureInPictureEnabled && (
              <button onClick={togglePiP} style={ctrlBtnStyle} title="Picture-in-Picture">
                <PictureInPicture2 size={18} />
              </button>
            )}
            <button onClick={toggleFullscreen} style={ctrlBtnStyle} title="Fullscreen">
              {isFullscreen ? <Minimize size={18} /> : <Maximize size={18} />}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

const topIconBtnStyle = {
  width: 38,
  height: 38,
  borderRadius: '50%',
  border: '1px solid rgba(255,255,255,0.18)',
  background: 'rgba(255,255,255,0.1)',
  backdropFilter: 'blur(14px)',
  color: 'white',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  cursor: 'pointer',
  WebkitAppRegion: 'no-drag',
};

const ctrlBtnStyle = {
  width: 36,
  height: 36,
  borderRadius: '50%',
  border: 'none',
  background: 'transparent',
  color: 'white',
  display: 'flex',
  alignItems: 'center',
  justifyContent: 'center',
  cursor: 'pointer',
};
