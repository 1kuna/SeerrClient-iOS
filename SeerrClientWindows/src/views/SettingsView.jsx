import React from 'react';
import { LogOut } from 'lucide-react';

export default function SettingsView({
  cfg, setCfg, loginUsername, handleSignOut, showSettingsAdvanced, setShowSettingsAdvanced,
}) {
  return (
    <div style={{ maxWidth: 520, display: 'flex', flexDirection: 'column', gap: 18 }}>
      <div className="section-title">Settings</div>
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
