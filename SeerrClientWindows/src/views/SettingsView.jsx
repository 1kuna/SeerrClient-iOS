import React, { useState } from 'react';
import { LogOut } from 'lucide-react';

const QUALITY_OPTIONS = [
  { id: '4k_compact', label: 'Balanced (4K · Fast Downloads)' },
  { id: '4k_full', label: 'Best Available (4K HDR)' },
  { id: '1080p', label: '1080p HD (Space Saver)' },
];

const IMPORT_SOURCES = [
  { id: 'netflix', label: 'Netflix CSV' },
  { id: 'letterboxd', label: 'Letterboxd CSV' },
  { id: 'trakt', label: 'Trakt JSON' },
  { id: 'simkl', label: 'Simkl JSON' },
];

export default function SettingsView({
  cfg, setCfg, loginUsername, handleSignOut, onHistoryImported, showSettingsAdvanced, setShowSettingsAdvanced,
}) {
  const [qualityPreset, setQualityPreset] = useState(() => localStorage.getItem('cinera_quality_preset') || '4k_compact');
  const [preferHDR, setPreferHDR] = useState(() => localStorage.getItem('cinera_hdr_mode') !== 'off');
  const [provider, setProvider] = useState('netflix');
  const [importing, setImporting] = useState(false);
  const [importMessage, setImportMessage] = useState('');

  async function importWatchHistory(event) {
    const file = event.target.files?.[0];
    event.target.value = '';
    if (!file) return;
    if (file.size > 32 * 1024 * 1024) {
      setImportMessage('Choose a watch history export no larger than 32 MB.');
      return;
    }
    setImporting(true);
    setImportMessage('Importing watch history…');
    try {
      const content = await file.text();
      const result = await window.kunaAPI.cinera?.importHistory({ provider, content });
      if (result?.ok) {
        setImportMessage(result.skipped
          ? `Imported ${result.imported} (${result.skipped} duplicates)`
          : `Imported ${result.imported}`);
        onHistoryImported();
      } else {
        setImportMessage(result?.error || 'Watch history import is unavailable on this server.');
      }
    } catch (_) {
      setImportMessage('The export could not be imported. Check the file and your connection, then try again.');
    } finally {
      setImporting(false);
    }
  }

  return (
    <div style={{ maxWidth: 520, display: 'flex', flexDirection: 'column', gap: 18 }}>
      <div className="section-title">Settings</div>

      <div className="glass-card" style={{ padding: 20, display: 'flex', flexDirection: 'column', gap: 14 }}>
        <div style={{ fontWeight: 700, fontSize: 15 }}>Playback & Downloads</div>
        <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
          <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>DEFAULT DOWNLOAD QUALITY</label>
          <select
            className="input"
            value={qualityPreset}
            onChange={(e) => {
              setQualityPreset(e.target.value);
              try { localStorage.setItem('cinera_quality_preset', e.target.value); } catch (_) {}
            }}
          >
            {QUALITY_OPTIONS.map((opt) => (
              <option key={opt.id} value={opt.id} style={{ background: '#0b0f19', color: '#f8fafc' }}>
                {opt.label}
              </option>
            ))}
          </select>
          <div style={{ fontSize: 12, color: 'var(--muted)' }}>
            New downloads start immediately with this preset — no quality prompt while browsing.
          </div>
        </div>

        <label style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12, paddingTop: 10, borderTop: '1px solid rgba(255,255,255,0.08)' }}>
          <span>Prefer 4K HDR on this PC</span>
          <input
            type="checkbox"
            role="switch"
            style={{ accentColor: '#3b82f6' }}
            checked={preferHDR}
            onChange={(event) => {
              const next = event.target.checked;
              const hdr = next ? 'on' : 'off';
              setPreferHDR(next);
              try { localStorage.setItem('cinera_hdr_mode', hdr); } catch (_) {}
              window.kunaAPI.cinera?.saveDevicePrefs({ hdr }).catch(() => {});
            }}
          />
        </label>
      </div>

      <div className="glass-card" style={{ padding: 20, display: 'flex', flexDirection: 'column', gap: 12 }}>
        <div style={{ fontWeight: 700, fontSize: 15 }}>Import Watch History</div>
        <label htmlFor="history-source">Source</label>
        <select
          id="history-source"
          className="input"
          value={provider}
          disabled={importing}
          onChange={(event) => {
            setProvider(event.target.value);
            setImportMessage('');
          }}
        >
          {IMPORT_SOURCES.map((source) => (
            <option key={source.id} value={source.id} style={{ background: '#0b0f19', color: '#f8fafc' }}>
              {source.label}
            </option>
          ))}
        </select>
        <label htmlFor="history-export">Export file</label>
        <input id="history-export" className="input" type="file" accept=".csv,.json" disabled={importing} onChange={importWatchHistory} />
        <div role="status" style={{ fontSize: 13, color: 'var(--muted)' }}>{importMessage}</div>
      </div>

      <div className="glass-card" style={{ padding: 20, display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12 }}>
        <div>
          <div style={{ fontWeight: 700, fontSize: 15 }}>Account</div>
          <div style={{ fontSize: 13, color: 'var(--muted)', marginTop: 3 }}>
            Signed in as <strong style={{ color: '#f8fafc' }}>{cfg.username || loginUsername || 'User'}</strong>
          </div>
        </div>
        <button className="btn-secondary" style={{ color: '#f87171', borderColor: 'rgba(248,113,113,0.35)' }} onClick={handleSignOut}>
          <LogOut size={15} /> Sign Out
        </button>
      </div>

      <div className="glass-card" style={{ padding: 20, display: 'flex', flexDirection: 'column', gap: 12 }}>
        <button
          type="button"
          onClick={() => setShowSettingsAdvanced((v) => !v)}
          style={{
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'space-between',
            background: 'none',
            border: 'none',
            color: 'inherit',
            padding: 0,
            cursor: 'pointer',
            fontWeight: 700,
            fontSize: 14,
          }}
        >
          <span>Advanced & Server</span>
          <span style={{ fontSize: 12, color: 'var(--muted)', fontWeight: 500 }}>
            {showSettingsAdvanced ? 'Hide' : (cfg.activeRoute === 'remote' ? 'Remote' : 'Local Network')}
          </span>
        </button>

        {showSettingsAdvanced && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 8, borderTop: '1px solid rgba(255,255,255,0.08)' }}>
            <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>
              Connection: <strong style={{ color: 'white' }}>{cfg.activeRoute === 'remote' ? 'Remote' : 'Local Network'}</strong>
            </div>
            <label style={{ fontSize: 11, color: 'var(--muted)' }}>LOCAL CATALOG SERVER</label>
            <input className="input" value={cfg.localSeerrURL} onChange={(e) => setCfg({ ...cfg, localSeerrURL: e.target.value })} />
            <label style={{ fontSize: 11, color: 'var(--muted)' }}>REMOTE CATALOG SERVER</label>
            <input className="input" value={cfg.remoteSeerrURL} onChange={(e) => setCfg({ ...cfg, remoteSeerrURL: e.target.value })} />
            <label style={{ fontSize: 11, color: 'var(--muted)' }}>LOCAL MEDIA SERVER</label>
            <input className="input" value={cfg.localJellyfinURL} onChange={(e) => setCfg({ ...cfg, localJellyfinURL: e.target.value })} />
            <label style={{ fontSize: 11, color: 'var(--muted)' }}>REMOTE MEDIA SERVER</label>
            <input className="input" value={cfg.remoteJellyfinURL} onChange={(e) => setCfg({ ...cfg, remoteJellyfinURL: e.target.value })} />
            <button
              className="btn-primary"
              onClick={async () => {
                const updated = await window.kunaAPI.state.update({
                  localSeerrURL: cfg.localSeerrURL,
                  remoteSeerrURL: cfg.remoteSeerrURL,
                  localJellyfinURL: cfg.localJellyfinURL,
                  remoteJellyfinURL: cfg.remoteJellyfinURL,
                });
                setCfg(updated);
              }}
            >
              Save & Reconnect
            </button>
          </div>
        )}
      </div>
    </div>
  );
}
