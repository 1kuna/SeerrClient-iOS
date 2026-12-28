// src/components/VideoPlayerModal.jsx
// Native-feeling full-screen HLS player using hls.js + Jellyfin PlaybackInfo
// with automatic resume and 10-second Jellyfin watch-progress sync.

import React, { useEffect, useRef, useState } from 'react';
import Hls from 'hls.js';
import { X, Maximize, Loader2, AlertTriangle } from 'lucide-react';

export default function VideoPlayerModal({ item, onClose }) {
  const videoRef = useRef(null);
  const hlsRef = useRef(null);
  const sessionRef = useRef(null);
  const [status, setStatus] = useState('loading');
  const [errorMsg, setErrorMsg] = useState('');

  useEffect(() => {
    let cancelled = false;
    let progressTimer = null;

    async function boot() {
      try {
        let resolved;
        if (item.directHLSURL) {
          resolved = { streamURL: item.directHLSURL, isHLS: true, playSessionId: null, mediaSourceId: null };
        } else {
          const mediaSourceId = item.MediaSources?.[0]?.Id || item.Id;
          resolved = await window.kunaAPI.resolvePlayback({
            itemId: item.Id,
            mediaSourceId,
          });
        }
        if (cancelled) return;
        sessionRef.current = resolved;

        const video = videoRef.current;
        if (!video) return;

        const resumeSeconds = (item.UserData?.PlaybackPositionTicks || 0) / 10_000_000;
        const hasResume = resumeSeconds > 15 && (item.UserData?.PlayedPercentage || 0) < 95;

        const onReadyToPlay = () => {
          setStatus('playing');
          if (hasResume) {
            try { video.currentTime = resumeSeconds; } catch (_) {}
          }
          video.play().catch(() => {});
        };

        if (resolved.isHLS && Hls.isSupported()) {
          const hls = new Hls({
            enableWorker: true,
            maxBufferLength: 30,
            startPosition: hasResume ? resumeSeconds : -1,
          });
          hlsRef.current = hls;
          hls.loadSource(resolved.streamURL);
          hls.attachMedia(video);
          hls.on(Hls.Events.MANIFEST_PARSED, onReadyToPlay);
          hls.on(Hls.Events.ERROR, (_, data) => {
            if (data.fatal) {
              if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
                hls.startLoad();
              } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
                hls.recoverMediaError();
              } else {
                setErrorMsg(`Playback error: ${data.details}`);
                setStatus('error');
              }
            }
          });
        } else {
          video.src = resolved.streamURL;
          video.addEventListener('loadedmetadata', onReadyToPlay, { once: true });
        }

        if (item.directHLSURL) return;

        // Report playback start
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

        // Sync watch progress every 10s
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
      } catch (err) {
        if (!cancelled) {
          setErrorMsg(err.message || 'Unable to start playback');
          setStatus('error');
        }
      }
    }

    boot();

    const onKeyDown = (e) => {
      const video = videoRef.current;
      if (e.key === 'Escape') handleClose();
      if (!video) return;
      if (e.key === ' ') {
        e.preventDefault();
        video.paused ? video.play() : video.pause();
      } else if (e.key === 'ArrowRight') {
        video.currentTime += 10;
      } else if (e.key === 'ArrowLeft') {
        video.currentTime = Math.max(0, video.currentTime - 10);
      } else if (e.key.toLowerCase() === 'f') {
        document.fullscreenElement ? document.exitFullscreen() : video.requestFullscreen?.();
      }
    };
    window.addEventListener('keydown', onKeyDown);

    return () => {
      cancelled = true;
      if (progressTimer) clearInterval(progressTimer);
      window.removeEventListener('keydown', onKeyDown);
      reportStopped();
      if (hlsRef.current) {
        hlsRef.current.destroy();
        hlsRef.current = null;
      }
    };
  }, [item.Id]);

  function reportStopped() {
    const video = videoRef.current;
    const sess = sessionRef.current;
    if (!sess) return;
    const secs = video && Number.isFinite(video.currentTime) ? video.currentTime : 0;
    window.kunaAPI.jellyfin({
      method: 'POST',
      path: '/Sessions/Playing/Stopped',
      body: {
        ItemId: item.Id,
        MediaSourceId: sess.mediaSourceId,
        PlaySessionId: sess.playSessionId,
        PositionTicks: Math.floor(secs * 10_000_000),
      },
    }).catch(() => {});
  }

  function handleClose() {
    reportStopped();
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    onClose();
  }

  return (
    <div className="player-overlay">
      <div className="player-topbar">
        <div>
          <div style={{ fontSize: 16, fontWeight: 700 }}>{item.SeriesName ? `${item.SeriesName} · ${item.Name}` : item.Name}</div>
          <div style={{ fontSize: 12, color: 'rgba(255,255,255,0.65)' }}>
            Space: Play/Pause · ←/→: ±10s · F: Fullscreen · Watch progress syncs automatically
          </div>
        </div>
        <div style={{ display: 'flex', gap: 10 }}>
          <button
            className="btn-secondary"
            onClick={() => videoRef.current?.requestFullscreen?.()}
          >
            <Maximize size={15} /> Fullscreen
          </button>
          <button className="btn-secondary" onClick={handleClose}>
            <X size={16} /> Close
          </button>
        </div>
      </div>

      {status === 'loading' && (
        <div style={{ position: 'absolute', inset: 0, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center', gap: 12, zIndex: 5 }}>
          <Loader2 size={34} className="spin" />
          <div style={{ color: 'rgba(255,255,255,0.75)' }}>Starting stream…</div>
        </div>
      )}

      {status === 'error' && (
        <div style={{ position: 'absolute', inset: 0, display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'center', gap: 14, zIndex: 5 }}>
          <AlertTriangle size={38} color="#f59e0b" />
          <div style={{ fontWeight: 700, fontSize: 18 }}>Unable to Play</div>
          <div style={{ color: 'rgba(255,255,255,0.7)', maxWidth: 460, textAlign: 'center' }}>{errorMsg}</div>
          <button className="btn-primary" onClick={handleClose}>Close</button>
        </div>
      )}

      <video ref={videoRef} className="player-video" controls autoPlay />
    </div>
  );
}
