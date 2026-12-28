// src/components/MpvOverlay.jsx
// Transparent Liquid Glass controls rendered in a pixel-locked child BrowserWindow
// floating over hardware-accelerated embedded mpv (RTX NVDEC / D3D11 Direct Play).

import React, { useEffect, useRef, useState } from 'react';
import {
  ArrowLeft, X, Minus, Square, Play, Pause, RotateCcw, RotateCw,
  Volume2, VolumeX, Maximize, Minimize, Loader2, Subtitles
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

export default function MpvOverlay() {
  const [st, setSt] = useState({
    active: true,
    title: '',
    timePos: 0,
    duration: 0,
    bufferedEnd: 0,
    paused: false,
    buffering: true,
    volume: 25,
    muted: false,
    isFullscreen: false,
    tracks: [],
    sid: 'no',
  });
  const [controlsVisible, setControlsVisible] = useState(true);
  const [subMenuOpen, setSubMenuOpen] = useState(false);
  const hideTimerRef = useRef(null);
  const dragRef = useRef(null);
  const scrubRef = useRef(false);

  const bumpControls = () => {
    setControlsVisible(true);
    if (hideTimerRef.current) clearTimeout(hideTimerRef.current);
    hideTimerRef.current = setTimeout(() => {
      setControlsVisible(false);
      setSubMenuOpen(false);
    }, 2600);
  };

  useEffect(() => {
    document.documentElement.style.background = 'transparent';
    document.body.style.background = 'transparent';
    const root = document.getElementById('root');
    if (root) root.style.background = 'transparent';

    const unsub = window.kunaAPI.mpv.onState((next) => {
      setSt(next);
    });

    const onKeyDown = (e) => {
      bumpControls();
      if (e.key === 'Escape') {
        if (st.isFullscreen) {
          window.kunaAPI.mpv.cmd('toggleFullscreen');
        } else {
          window.kunaAPI.mpv.cmd('close');
        }
      } else if (e.key === ' ') {
        e.preventDefault();
        window.kunaAPI.mpv.cmd('togglePause');
      } else if (e.key === 'ArrowRight') {
        window.kunaAPI.mpv.cmd('seekRelative', 10);
      } else if (e.key === 'ArrowLeft') {
        window.kunaAPI.mpv.cmd('seekRelative', -10);
      } else if (e.key.toLowerCase() === 'f') {
        window.kunaAPI.mpv.cmd('toggleFullscreen');
      } else if (e.key.toLowerCase() === 'm') {
        window.kunaAPI.mpv.cmd('toggleMute');
      }
    };

    const onMouseMove = (e) => {
      if (dragRef.current) {
        const dx = e.screenX - dragRef.current.x;
        const dy = e.screenY - dragRef.current.y;
        dragRef.current = { x: e.screenX, y: e.screenY };
        if (dx !== 0 || dy !== 0) {
          window.kunaAPI.mpv.cmd('moveBy', { dx, dy });
        }
      }
    };
    const onMouseUp = () => {
      dragRef.current = null;
      scrubRef.current = false;
    };

    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('mousemove', onMouseMove);
    window.addEventListener('mouseup', onMouseUp);
    bumpControls();

    return () => {
      unsub?.();
      if (hideTimerRef.current) clearTimeout(hideTimerRef.current);
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mouseup', onMouseUp);
    };
  }, [st.isFullscreen]);

  const showUI = controlsVisible || st.paused || st.buffering || subMenuOpen;
  const pct = st.duration > 0 ? Math.min(100, (st.timePos / st.duration) * 100) : 0;
  const bufPct = st.duration > 0 ? Math.min(100, (st.bufferedEnd / st.duration) * 100) : 0;

  const seekFromEvent = (e) => {
    if (!st.duration) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const frac = Math.max(0, Math.min(1, (e.clientX - rect.left) / rect.width));
    window.kunaAPI.mpv.cmd('seekAbsolute', frac * st.duration);
    bumpControls();
  };

  return (
    <div
      onMouseMove={bumpControls}
      style={{
        position: 'fixed',
        inset: 0,
        background: 'transparent',
        display: 'flex',
        flexDirection: 'column',
        justifyContent: 'space-between',
        cursor: showUI ? 'default' : 'none',
        userSelect: 'none',
      }}
    >
      {/* Top Bar (draggable anywhere except buttons) */}
      <div
        onMouseDown={(e) => {
          if (e.target.closest('button')) return;
          dragRef.current = { x: e.screenX, y: e.screenY };
        }}
        style={{
          padding: '18px 22px 42px',
          background: 'linear-gradient(to bottom, rgba(0,0,0,0.82), transparent)',
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 14,
          opacity: showUI ? 1 : 0,
          transition: 'opacity 0.2s ease',
          cursor: 'grab',
        }}
      >
        <div style={{ display: 'flex', alignItems: 'center', gap: 14, minWidth: 0 }}>
          <button
            onClick={() => window.kunaAPI.mpv.cmd('close')}
            title="Back (Esc)"
            style={topIconBtnStyle}
          >
            <ArrowLeft size={18} />
          </button>
          <div style={{ fontSize: 17, fontWeight: 700, textShadow: '0 2px 10px rgba(0,0,0,0.8)', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
            {st.title}
          </div>
        </div>

        <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
          {!st.isFullscreen && (
            <>
              <button onClick={() => window.kunaAPI.mpv.cmd('minimize')} title="Minimize" style={topIconBtnStyle}>
                <Minus size={16} />
              </button>
              <button onClick={() => window.kunaAPI.mpv.cmd('maximize')} title="Maximize / Restore" style={topIconBtnStyle}>
                <Square size={13} />
              </button>
            </>
          )}
          <button onClick={() => window.kunaAPI.mpv.cmd('close')} title="Close (Esc)" style={topIconBtnStyle}>
            <X size={18} />
          </button>
        </div>
      </div>

      {/* Center click area (click = play/pause, double-click = fullscreen) */}
      <div
        onClick={() => { setSubMenuOpen(false); window.kunaAPI.mpv.cmd('togglePause'); bumpControls(); }}
        onDoubleClick={() => window.kunaAPI.mpv.cmd('toggleFullscreen')}
        style={{
          flex: 1,
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'center',
        }}
      >
        {st.buffering && <Loader2 size={44} color="rgba(255,255,255,0.9)" className="spin" />}
      </div>

      {/* Bottom Controls */}
      <div
        style={{
          padding: '44px 26px 20px',
          background: 'linear-gradient(to top, rgba(0,0,0,0.88), transparent)',
          opacity: showUI ? 1 : 0,
          transition: 'opacity 0.2s ease',
        }}
      >
        {/* Scrub Bar (click OR drag for instant <50ms mpv seeking) */}
        <div
          onMouseDown={(e) => { scrubRef.current = true; seekFromEvent(e); }}
          onMouseMove={(e) => { if (scrubRef.current) seekFromEvent(e); }}
          style={{ height: 18, display: 'flex', alignItems: 'center', cursor: 'pointer', marginBottom: 8 }}
        >
          <div style={{ position: 'relative', width: '100%', height: 4, borderRadius: 999, background: 'rgba(255,255,255,0.22)', overflow: 'hidden' }}>
            <div style={{ position: 'absolute', inset: 0, width: `${bufPct}%`, background: 'rgba(255,255,255,0.32)' }} />
            <div style={{ position: 'absolute', inset: 0, width: `${pct}%`, background: 'linear-gradient(90deg, #3b82f6, #60a5fa)', borderRadius: 999 }} />
          </div>
        </div>

        <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 14 }}>
            <button onClick={() => window.kunaAPI.mpv.cmd('togglePause')} style={ctrlBtnStyle} title={st.paused ? 'Play' : 'Pause'}>
              {st.paused ? <Play size={20} fill="white" /> : <Pause size={20} fill="white" />}
            </button>
            <button onClick={() => window.kunaAPI.mpv.cmd('seekRelative', -10)} style={ctrlBtnStyle} title="Back 10s">
              <RotateCcw size={18} />
            </button>
            <button onClick={() => window.kunaAPI.mpv.cmd('seekRelative', 10)} style={ctrlBtnStyle} title="Forward 10s">
              <RotateCw size={18} />
            </button>

            <div style={{ display: 'flex', alignItems: 'center', gap: 8, marginLeft: 4 }}>
              <button onClick={() => window.kunaAPI.mpv.cmd('toggleMute')} style={ctrlBtnStyle} title="Mute">
                {st.muted || st.volume === 0 ? <VolumeX size={18} /> : <Volume2 size={18} />}
              </button>
              <input
                type="range"
                min="0"
                max="100"
                step="1"
                value={st.muted ? 0 : st.volume}
                onChange={(e) => {
                  const val = parseInt(e.target.value, 10);
                  try { localStorage.setItem('kuna_player_volume', String(val / 100)); } catch (_) {}
                  window.kunaAPI.mpv.cmd('setVolume', val);
                }}
                style={{ width: 82, accentColor: '#60a5fa', cursor: 'pointer' }}
              />
            </div>

            <div style={{ fontSize: 13, color: 'rgba(255,255,255,0.85)', fontVariantNumeric: 'tabular-nums', marginLeft: 6 }}>
              {fmtTime(st.timePos)} <span style={{ color: 'rgba(255,255,255,0.45)' }}>/ {fmtTime(st.duration)}</span>
            </div>
          </div>

          <div style={{ display: 'flex', alignItems: 'center', gap: 8, position: 'relative' }}>
            {st.tracks.length > 0 && (
              <>
                <button
                  onClick={() => setSubMenuOpen((o) => !o)}
                  style={{ ...ctrlBtnStyle, color: st.sid !== 'no' ? '#60a5fa' : 'white' }}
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
                      className={st.sid === 'no' ? 'btn-primary' : 'btn-secondary'}
                      style={{ padding: '6px 10px', fontSize: 12, justifyContent: 'flex-start' }}
                      onClick={() => { window.kunaAPI.mpv.cmd('setSid', 'no'); setSubMenuOpen(false); }}
                    >
                      Off
                    </button>
                    {st.tracks.map((t) => (
                      <button
                        key={t.id}
                        className={st.sid === t.id ? 'btn-primary' : 'btn-secondary'}
                        style={{ padding: '6px 10px', fontSize: 12, justifyContent: 'flex-start' }}
                        onClick={() => { window.kunaAPI.mpv.cmd('setSid', t.id); setSubMenuOpen(false); }}
                      >
                        {t.label}
                      </button>
                    ))}
                  </div>
                )}
              </>
            )}
            <button onClick={() => window.kunaAPI.mpv.cmd('toggleFullscreen')} style={ctrlBtnStyle} title="Fullscreen">
              {st.isFullscreen ? <Minimize size={18} /> : <Maximize size={18} />}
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
