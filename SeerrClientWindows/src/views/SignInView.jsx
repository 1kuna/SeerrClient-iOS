import React from 'react';

export default function SignInView({
  loginForm, setLoginForm, loginBusy, loginErr, handleSignIn,
  showLoginAdvanced, setShowLoginAdvanced,
}) {
  return (
    <div style={{ flex: 1, display: 'flex', alignItems: 'center', justifyContent: 'center', padding: 32 }}>
      <form className="glass-card" onSubmit={handleSignIn} style={{ width: '100%', maxWidth: 400, padding: 30, display: 'flex', flexDirection: 'column', gap: 14 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 12, marginBottom: 4 }}>
          <img src="./cinera-mark.png" alt="Cinera" style={{ width: 38, height: 38, objectFit: 'contain' }} />
          <div>
            <div style={{ fontSize: 21, fontWeight: 800 }}>Sign in to Cinera</div>
            <div style={{ fontSize: 12.5, color: 'var(--muted)' }}>One sign-in unlocks your library, watchlist, and downloads.</div>
          </div>
        </div>

        <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>USERNAME</label>
        <input className="input" value={loginForm.username} onChange={(e) => setLoginForm({ ...loginForm, username: e.target.value })} />

        <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>PASSWORD</label>
        <input className="input" type="password" value={loginForm.password} onChange={(e) => setLoginForm({ ...loginForm, password: e.target.value })} autoFocus />

        {loginErr && <div style={{ color: '#f87171', fontSize: 13 }}>{loginErr}</div>}

        <button className="btn-primary" type="submit" disabled={loginBusy || !loginForm.password} style={{ marginTop: 6 }}>
          {loginBusy ? 'Signing in…' : 'Sign In'}
        </button>

        <button
          type="button"
          onClick={() => setShowLoginAdvanced((v) => !v)}
          style={{ background: 'none', border: 'none', color: 'var(--muted)', fontSize: 12, cursor: 'pointer', padding: '4px 0', alignSelf: 'center' }}
        >
          {showLoginAdvanced ? 'Hide Server Options' : 'Server Options'}
        </button>

        {showLoginAdvanced && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: 10, paddingTop: 4, borderTop: '1px solid rgba(255,255,255,0.08)' }}>
            <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>CATALOG SERVER</label>
            <input className="input" value={loginForm.localSeerrURL} onChange={(e) => setLoginForm({ ...loginForm, localSeerrURL: e.target.value })} />

            <label style={{ fontSize: 11, fontWeight: 700, color: 'var(--muted)' }}>MEDIA SERVER</label>
            <input className="input" value={loginForm.localJellyfinURL} onChange={(e) => setLoginForm({ ...loginForm, localJellyfinURL: e.target.value })} />
          </div>
        )}
      </form>
    </div>
  );
}
