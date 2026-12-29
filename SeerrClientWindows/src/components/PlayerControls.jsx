import React, { useEffect, useState } from 'react';
import {
  ArrowLeft, X, Minus, Square, Play, Pause, RotateCcw, RotateCw,
  Volume2, VolumeX, Maximize, Minimize, Subtitles, PictureInPicture2,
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

export function PlayerTitlebar({ controlsVisible, status, paused, isFullscreen, handleClose, titleText }) {
  return (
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
  );
}

export default function PlayerControls({
  videoRef, sessionRef, scrubBarRef, currentTime, setCurrentTime, duration, bufferedEnd,
  controlsVisible, paused, muted, setMuted, volume, setVolume,
  subtitleTracks, activeSubIndex, setActiveSubIndex, isFullscreen,
  bumpControls, togglePlay, skip, toggleFullscreen,
}) {
  const [subMenuOpen, setSubMenuOpen] = useState(false);
  const [scrubHoverPct, setScrubHoverPct] = useState(null);
  const [isScrubbing, setIsScrubbing] = useState(false);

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

  return (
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
