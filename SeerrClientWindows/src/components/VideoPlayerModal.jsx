import React, { useEffect, useRef, useState } from 'react';
import { Play, Loader2, AlertTriangle, RefreshCw } from 'lucide-react';
import PlayerControls, { PlayerTitlebar } from './PlayerControls.jsx';
import startPlaybackStream, { reportCompletion } from './startPlaybackStream.js';
import { findActiveCueText, parseVTT } from './vttParser.mjs';

export default function VideoPlayerModal({ item, nextEpisode = null, onPlayNext = null, onClose }) {
  const containerRef = useRef(null);
  const videoRef = useRef(null);
  const hlsRef = useRef(null);
  const sessionRef = useRef(null);
  const progressSession = useRef(null);
  const hideTimerRef = useRef(null);
  const stoppedRef = useRef(false);
  const lastTimeRef = useRef(0);
  const pendingSeekRef = useRef(null);
  const seekCommitTimerRef = useRef(null);
  const lastMousePosRef = useRef({ x: -1, y: -1 });
  const handoffPausedRef = useRef(false);
  const resumeHeartbeatRef = useRef(null);

  const [status, setStatus] = useState('loading'); // loading | ready | error
  const [buffering, setBuffering] = useState(true);
  const [errorMsg, setErrorMsg] = useState('');
  const [handedOffTo, setHandedOffTo] = useState(null);
  const [resumingFromHandoff, setResumingFromHandoff] = useState(false);
  const [syncStatus, setSyncStatus] = useState({ ended: false, paused: false });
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
  const [subCues, setSubCues] = useState([]);
  const [subStatus, setSubStatus] = useState(''); // '' | 'loading' | 'error'
  const scrubBarRef = useRef(null);
  const [upNextDismissed, setUpNextDismissed] = useState(false);
  const [upNextCountdown, setUpNextCountdown] = useState(null);
  const upNextTriggeredRef = useRef(false);

  // Reset Up Next & subtitle state when switching episodes
  useEffect(() => {
    setUpNextDismissed(false);
    setUpNextCountdown(null);
    upNextTriggeredRef.current = false;
    stoppedRef.current = false;
    lastTimeRef.current = 0;
    handoffPausedRef.current = false;
    setHandedOffTo(null);
    setResumingFromHandoff(false);
    setSyncStatus({ ended: false, paused: false });
    setActiveSubIndex(null);
    setSubCues([]);
    setSubStatus('');
  }, [item.Id]);

  // Fetch and parse selected WebVTT track directly instead of relying on Chromium's flaky dynamic <track> element
  useEffect(() => {
    if (activeSubIndex == null) {
      setSubCues([]);
      setSubStatus('');
      return;
    }
    const track = subtitleTracks.find((s) => s.index === activeSubIndex);
    if (!track?.url) {
      setSubCues([]);
      setSubStatus('');
      return;
    }
    let cancelled = false;
    const ctrl = new AbortController();
    setSubCues([]);
    setSubStatus('loading');
    const loader = window.kunaAPI?.fetchSubtitle
      ? window.kunaAPI.fetchSubtitle(track.url)
      : fetch(track.url, { signal: ctrl.signal }).then((res) => {
          if (!res.ok) throw new Error(`HTTP ${res.status}`);
          return res.text();
        });
    loader
      .then((vttText) => {
        if (cancelled) return;
        setSubCues(parseVTT(vttText));
        setSubStatus('');
      })
      .catch((err) => {
        if (cancelled) return;
        setSubCues([]);
        setSubStatus('error');
        console.warn('Subtitle load failed:', err);
      });
    return () => {
      cancelled = true;
      ctrl.abort();
    };
  }, [activeSubIndex, subtitleTracks]);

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
    const playbackId = window.crypto.randomUUID();
    progressSession.current = playbackId;
    const stopStream = startPlaybackStream({
      item, playbackId, volume, videoRef, hlsRef, sessionRef, stoppedRef, lastTimeRef,
      handoffPausedRef, resumeHeartbeatRef,
      onHandedOff: (devName) => {
        setHandedOffTo(devName || 'another device');
        setPaused(true);
        setControlsVisible(true);
      },
      onSyncStatus: (st) => setSyncStatus(st),
      bumpControls, reportStopped, onClose, setStatus, setBuffering, setErrorMsg, setSubtitleTracks,
    });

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
        togglePlay();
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
      stopStream();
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
    if (item.syncLeaderDeviceId) {
      stoppedRef.current = true;
      return;
    }
    if (handoffPausedRef.current) {
      // Another device owns Handoff now — never clear its Handoff session or overwrite its Jellyfin progress
      stoppedRef.current = true;
      return;
    }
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
          mediaType: item.mediaType || 'movie',
          sessionId: progressSession.current,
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
      reqs.push(reportCompletion(item, progressSession.current, secs, video?.duration));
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
    const stopped = reportStopped();
    await Promise.race([stopped, new Promise((r) => setTimeout(r, 1200))]);
    onClose(stopped);
  }

  async function resumeHereFromHandoff() {
    if (resumingFromHandoff) return;
    setResumingFromHandoff(true);
    try {
      const res = await window.kunaAPI.handoff.takeover({ reuseStream: false }).catch(() => null);
      const sess = res?.session;
      const v = videoRef.current;
      if (v) {
        if (sess && Number.isFinite(sess.positionSeconds) && sess.positionSeconds > 1) {
          v.currentTime = sess.positionSeconds;
          setCurrentTime(sess.positionSeconds);
          lastTimeRef.current = sess.positionSeconds;
        }
        v.play().catch(() => {});
      }
      handoffPausedRef.current = false;
      setHandedOffTo(null);
      resumeHeartbeatRef.current?.();
      bumpControls();
    } finally {
      setResumingFromHandoff(false);
    }
  }

  function togglePlay() {
    if (handoffPausedRef.current) {
      resumeHereFromHandoff();
      return;
    }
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
      </video>

      {/* Custom Cinema Caption Overlay (avoids Chromium dynamic <track> mode bugs) */}
      {activeSubIndex != null && (() => {
        const captionText = findActiveCueText(subCues, currentTime);
        const notice = subStatus === 'loading' ? 'Loading captions…' : subStatus === 'error' ? 'Couldn’t load captions' : '';
        const textToShow = captionText || notice;
        if (!textToShow) return null;
        return (
          <div
            style={{
              position: 'absolute',
              left: '8%',
              right: '8%',
              bottom: controlsVisible ? 116 : 38,
              zIndex: 12,
              display: 'flex',
              justifyContent: 'center',
              pointerEvents: 'none',
              transition: 'bottom 0.22s ease',
            }}
          >
            <div
              style={{
                background: 'rgba(6, 9, 16, 0.78)',
                color: notice ? 'rgba(255,255,255,0.75)' : '#ffffff',
                fontSize: notice ? 14 : 'clamp(20px, 2.2vw, 32px)',
                fontWeight: notice ? 500 : 600,
                lineHeight: 1.35,
                textAlign: 'center',
                whiteSpace: 'pre-line',
                padding: notice ? '6px 14px' : '8px 18px',
                borderRadius: 10,
                textShadow: '0 2px 6px rgba(0,0,0,0.95)',
                maxWidth: '90%',
              }}
            >
              {textToShow}
            </div>
          </div>
        );
      })()}

      <PlayerTitlebar
        controlsVisible={controlsVisible}
        status={status}
        paused={paused}
        isFullscreen={isFullscreen}
        handleClose={handleClose}
        titleText={titleText}
      />

      {/* Subtle Sync Follower Pill */}
      {item.syncLeaderDeviceId && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            top: 20,
            left: '50%',
            transform: 'translateX(-50%)',
            zIndex: 18,
            padding: '6px 14px',
            borderRadius: 999,
            background: 'rgba(10, 14, 24, 0.85)',
            display: 'flex',
            alignItems: 'center',
            gap: 8,
            fontSize: 12.5,
            fontWeight: 600,
          }}
        >
          <span
            style={{
              width: 8,
              height: 8,
              borderRadius: '50%',
              background: syncStatus.ended ? '#f59e0b' : (syncStatus.paused ? '#facc15' : '#22c55e'),
            }}
          />
          <span>
            {syncStatus.ended
              ? `${item.syncLeaderDeviceName || 'Other device'} stopped`
              : (syncStatus.paused
                  ? `Paused · ${item.syncLeaderDeviceName || 'Other device'}`
                  : `Synced · ${item.syncLeaderDeviceName || 'Other device'}`)}
          </span>
        </div>
      )}

      {/* Paused In-Place Overlay After Phone / Device Switch */}
      {handedOffTo && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            zIndex: 24,
            padding: '24px 28px',
            maxWidth: 400,
            textAlign: 'center',
            background: 'rgba(10, 14, 24, 0.92)',
            borderColor: 'rgba(255, 255, 255, 0.18)',
            boxShadow: '0 20px 50px rgba(0, 0, 0, 0.72)',
            display: 'flex',
            flexDirection: 'column',
            alignItems: 'center',
            gap: 12,
          }}
        >
          <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontSize: 12, fontWeight: 700, letterSpacing: '0.06em', textTransform: 'uppercase', color: '#60a5fa' }}>
            <span className="live-dot" /> Handed Off
          </div>
          <div style={{ fontSize: 18, fontWeight: 700, color: '#ffffff' }}>
            Paused · Playing on {handedOffTo}
          </div>
          <div style={{ fontSize: 13, color: 'var(--muted)', lineHeight: 1.45 }}>
            Your PC is paused right where you left off. Resume here anytime to pick up from {handedOffTo}.
          </div>
          <div style={{ display: 'flex', gap: 10, marginTop: 6 }}>
            <button
              className="btn-primary"
              disabled={resumingFromHandoff}
              onClick={resumeHereFromHandoff}
              style={{ padding: '9px 18px', borderRadius: 999, display: 'flex', alignItems: 'center', gap: 6 }}
            >
              {resumingFromHandoff ? <RefreshCw size={14} className="spin" /> : <Play size={14} fill="white" />}
              {resumingFromHandoff ? 'Syncing…' : 'Resume Here'}
            </button>
            <button
              className="btn-secondary"
              onClick={handleClose}
              style={{ padding: '9px 16px', borderRadius: 999 }}
            >
              Close
            </button>
          </div>
        </div>
      )}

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

      <PlayerControls
        videoRef={videoRef}
        sessionRef={sessionRef}
        scrubBarRef={scrubBarRef}
        currentTime={currentTime}
        setCurrentTime={setCurrentTime}
        duration={duration}
        bufferedEnd={bufferedEnd}
        controlsVisible={controlsVisible}
        paused={paused}
        muted={muted}
        setMuted={setMuted}
        volume={volume}
        setVolume={setVolume}
        subtitleTracks={subtitleTracks}
        activeSubIndex={activeSubIndex}
        setActiveSubIndex={setActiveSubIndex}
        isFullscreen={isFullscreen}
        bumpControls={bumpControls}
        togglePlay={togglePlay}
        skip={skip}
        toggleFullscreen={toggleFullscreen}
      />
    </div>
  );
}
