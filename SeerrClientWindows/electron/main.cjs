// electron/main.cjs
// Kuna Seerr for Windows — Main Process
// Handles frameless Windows 11 Mica glass window, persistent Seerr/Jellyfin/qBit
// credentials, CORS-free API proxying, and automatic LAN <-> Tailscale Funnel routing.

const { app, BrowserWindow, ipcMain, shell } = require('electron');
const path = require('path');
const fs = require('fs');
const { pathToFileURL } = require('url');
const { EmbeddedMpvController } = require('./mpvPlayer.cjs');

const STORE_PATH = path.join(app.getPath('userData'), 'kuna-seerr-state.json');

const DEFAULT_STATE = {
  autoSwitch: true,
  localSeerrURL: 'http://192.168.0.64:5055',
  remoteSeerrURL: 'https://z-home-media.tail82cb7a.ts.net',
  localJellyfinURL: 'http://192.168.0.64:8096',
  remoteJellyfinURL: 'https://z-home-media.tail82cb7a.ts.net:8443',
  seerrCookie: '',
  username: 'kuna',
  jellyfinToken: '',
  jellyfinUserId: '',
  qbitEnabled: false,
  qbitURL: 'http://192.168.0.64:8080',
  qbitUsername: 'admin',
  qbitPassword: '',
  qbitCookie: '',
  defaultPreset: '4k_compact',
  deviceId: 'kuna-seerr-win-' + Math.random().toString(36).slice(2, 10),
};

let state = loadState();
let activeRoute = 'lan'; // 'lan' | 'remote'
let mainWindow = null;
let mpvController = null;

function loadState() {
  try {
    if (fs.existsSync(STORE_PATH)) {
      const parsed = JSON.parse(fs.readFileSync(STORE_PATH, 'utf8'));
      return { ...DEFAULT_STATE, ...parsed };
    }
  } catch (err) {
    console.error('Failed to read state:', err);
  }
  return { ...DEFAULT_STATE };
}

function saveState(patch = {}) {
  state = { ...state, ...patch };
  try {
    fs.mkdirSync(path.dirname(STORE_PATH), { recursive: true });
    fs.writeFileSync(STORE_PATH, JSON.stringify(state, null, 2), 'utf8');
  } catch (err) {
    console.error('Failed to save state:', err);
  }
  return state;
}

function normalizeURL(raw) {
  let s = (raw || '').trim();
  while (s.endsWith('/')) s = s.slice(0, -1);
  if (s && !s.includes('://')) s = 'http://' + s;
  return s;
}

function activeSeerrBase() {
  return normalizeURL(activeRoute === 'remote' ? state.remoteSeerrURL : state.localSeerrURL);
}

function activeJellyfinBase() {
  return normalizeURL(activeRoute === 'remote' ? state.remoteJellyfinURL : state.localJellyfinURL);
}

function jellyfinAuthHeader(token) {
  let h = `MediaBrowser Client="Kuna Seerr Windows", Device="Windows PC", DeviceId="${state.deviceId}", Version="1.1.0"`;
  if (token) h += `, Token="${token}"`;
  return h;
}

async function resolveBestRoute() {
  const lan = normalizeURL(state.localSeerrURL);
  const rem = normalizeURL(state.remoteSeerrURL);
  if (!state.autoSwitch || !rem) {
    activeRoute = 'lan';
    return { route: activeRoute, seerrURL: activeSeerrBase(), jellyfinURL: activeJellyfinBase() };
  }
  try {
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), 1400);
    const res = await fetch(`${lan}/api/v1/status`, { signal: ctrl.signal });
    clearTimeout(timer);
    if (res.status >= 200 && res.status < 500) {
      activeRoute = 'lan';
      return { route: activeRoute, seerrURL: activeSeerrBase(), jellyfinURL: activeJellyfinBase() };
    }
  } catch (_) {}
  activeRoute = 'remote';
  return { route: activeRoute, seerrURL: activeSeerrBase(), jellyfinURL: activeJellyfinBase() };
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1320,
    height: 860,
    minWidth: 960,
    minHeight: 640,
    frame: false,
    titleBarStyle: 'hidden',
    backgroundColor: '#0b0f19',
    backgroundMaterial: process.platform === 'win32' ? 'mica' : undefined,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true,
      nodeIntegration: false,
    },
  });

  if (process.env.VITE_DEV_SERVER_URL) {
    mainWindow.loadURL(process.env.VITE_DEV_SERVER_URL);
  } else {
    mainWindow.loadFile(path.join(__dirname, '..', 'dist', 'index.html'));
  }

  mainWindow.on('closed', () => {
    mainWindow = null;
  });

  if (!mpvController) {
    mpvController = new EmbeddedMpvController({
      getMainWindow: () => mainWindow,
      getOverlayURL: () => {
        if (process.env.VITE_DEV_SERVER_URL) {
          return `${process.env.VITE_DEV_SERVER_URL}?overlay=1`;
        }
        return `${pathToFileURL(path.join(__dirname, '..', 'dist', 'index.html')).href}?overlay=1`;
      },
      preloadPath: path.join(__dirname, 'preload.cjs'),
      getActiveJellyfinBase: () => activeJellyfinBase(),
      getState: () => state,
      jellyfinRequest: async ({ method = 'GET', path: reqPath, body }) => {
        const base = activeJellyfinBase();
        const url = `${base}${reqPath.startsWith('/') ? '' : '/'}${reqPath}`;
        const headers = { Authorization: jellyfinAuthHeader(state.jellyfinToken) };
        if (body !== undefined) headers['Content-Type'] = 'application/json';
        const res = await fetch(url, {
          method,
          headers,
          body: body !== undefined ? JSON.stringify(body) : undefined,
        });
        const text = await res.text();
        return text ? JSON.parse(text) : {};
      },
      handoffRequest: async (kind, payload) => {
        if (!state.jellyfinToken) return { ok: false, shouldPause: false };
        const base = activePlayNowBase();
        const r = await fetch(`${base}/api/handoff/${kind}?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            ...payload,
            deviceId: state.deviceId,
            deviceName: 'Windows PC',
            platform: 'windows',
          }),
        });
        return r.ok ? await r.json() : { ok: false, shouldPause: false };
      },
    });
  }
}

app.whenReady().then(async () => {
  await resolveBestRoute();
  createWindow();
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});

// Window Controls
ipcMain.handle('win:minimize', () => mainWindow?.minimize());
ipcMain.handle('win:maximize', () => {
  if (!mainWindow) return;
  mainWindow.isMaximized() ? mainWindow.unmaximize() : mainWindow.maximize();
});
ipcMain.handle('win:close', () => mainWindow?.close());
ipcMain.handle('win:isMaximized', () => mainWindow?.isMaximized() ?? false);
ipcMain.handle('shell:openExternal', (_, url) => shell.openExternal(url));

// State & Route
ipcMain.handle('state:get', () => ({
  ...state,
  activeRoute,
  activeSeerrURL: activeSeerrBase(),
  activeJellyfinURL: activeJellyfinBase(),
}));
ipcMain.handle('state:update', async (_, patch) => {
  saveState(patch);
  const r = await resolveBestRoute();
  return { ...state, activeRoute: r.route, activeSeerrURL: r.seerrURL, activeJellyfinURL: r.jellyfinURL };
});
ipcMain.handle('route:resolve', async () => resolveBestRoute());

// Unified Sign-In (Seerr + Jellyfin in 1 click)
ipcMain.handle('auth:signIn', async (_, { localSeerrURL, remoteSeerrURL, localJellyfinURL, remoteJellyfinURL, username, password }) => {
  saveState({
    localSeerrURL: localSeerrURL || state.localSeerrURL,
    remoteSeerrURL: remoteSeerrURL ?? state.remoteSeerrURL,
    localJellyfinURL: localJellyfinURL || state.localJellyfinURL,
    remoteJellyfinURL: remoteJellyfinURL ?? state.remoteJellyfinURL,
    username,
  });
  await resolveBestRoute();

  // 1. Seerr login (Jellyfin auth)
  const seerrRes = await fetch(`${activeSeerrBase()}/api/v1/auth/jellyfin`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({ username, password }),
  });
  if (!seerrRes.ok) {
    throw new Error(`Seerr login failed (HTTP ${seerrRes.status})`);
  }
  const setCookies = seerrRes.headers.getSetCookie ? seerrRes.headers.getSetCookie() : [];
  const cookieHeader = setCookies.map((c) => c.split(';')[0]).join('; ');
  if (cookieHeader) saveState({ seerrCookie: cookieHeader });

  // 2. Jellyfin login
  const jfRes = await fetch(`${activeJellyfinBase()}/Users/AuthenticateByName`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: jellyfinAuthHeader(null),
    },
    body: JSON.stringify({ Username: username, Pw: password }),
  });
  if (!jfRes.ok) {
    throw new Error(`Jellyfin login failed (HTTP ${jfRes.status})`);
  }
  const jfData = await jfRes.json();
  saveState({
    jellyfinToken: jfData.AccessToken,
    jellyfinUserId: jfData.User?.Id || '',
    username: jfData.User?.Name || username,
  });

  return {
    ...state,
    activeRoute,
    activeSeerrURL: activeSeerrBase(),
    activeJellyfinURL: activeJellyfinBase(),
  };
});

ipcMain.handle('auth:signOut', () => {
  saveState({ seerrCookie: '', jellyfinToken: '', jellyfinUserId: '' });
  return { ok: true };
});

// Seerr Proxy
ipcMain.handle('seerr:request', async (_, { method = 'GET', path: reqPath, body }) => {
  const url = `${activeSeerrBase()}${reqPath}`;
  const headers = { Accept: 'application/json' };
  if (state.seerrCookie) headers.Cookie = state.seerrCookie;
  if (body !== undefined) headers['Content-Type'] = 'application/json';

  const res = await fetch(url, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) {
    const txt = await res.text().catch(() => '');
    throw new Error(`Seerr HTTP ${res.status}: ${txt.slice(0, 180)}`);
  }
  const text = await res.text();
  return text ? JSON.parse(text) : {};
});

// Jellyfin Proxy
ipcMain.handle('jellyfin:request', async (_, { method = 'GET', path: reqPath, body }) => {
  const url = `${activeJellyfinBase()}${reqPath}`;
  const headers = {
    Accept: 'application/json',
    Authorization: jellyfinAuthHeader(state.jellyfinToken),
  };
  if (body !== undefined) headers['Content-Type'] = 'application/json';

  const res = await fetch(url, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) {
    const txt = await res.text().catch(() => '');
    throw new Error(`Jellyfin HTTP ${res.status}: ${txt.slice(0, 180)}`);
  }
  const text = await res.text();
  return text ? JSON.parse(text) : {};
});

// Jellyfin PlaybackInfo -> Direct Play (H.264/VP9/AV1 MP4) or 0.12s QSV H.264 HLS (no subtitle burn-in)
ipcMain.handle('jellyfin:resolvePlayback', async (_, { itemId, mediaSourceId }) => {
  const base = activeJellyfinBase();
  const isRemote = activeRoute === 'remote';
  const maxBitrate = isRemote ? 35000000 : 120000000;

  const body = {
    UserId: state.jellyfinUserId,
    MaxStreamingBitrate: maxBitrate,
    AutoOpenLiveStream: true,
    MediaSourceId: mediaSourceId || itemId,
    // Prevent Jellyfin from blocking 20-30s extracting/burning-in embedded MKV subtitle tracks
    SubtitleStreamIndex: -1,
    DeviceProfile: {
      MaxStreamingBitrate: maxBitrate,
      DirectPlayProfiles: [
        // Only advertise codecs Electron's Chromium reliably decodes natively;
        // 4K HEVC/MKV uses Jellyfin's Intel QuickSync H.264 HLS (~0.12s first segment).
        { Container: 'mp4,m4v,mov,webm', Type: 'Video', VideoCodec: 'h264,vp9,av1', AudioCodec: 'aac,mp3,opus,flac' },
      ],
      TranscodingProfiles: [
        {
          Container: 'mp4',
          Type: 'Video',
          AudioCodec: 'aac',
          VideoCodec: 'h264',
          Context: 'Streaming',
          Protocol: 'hls',
          MaxAudioChannels: '6',
          MinSegments: 1,
          BreakOnNonKeyFrames: true,
          CopyTimestamps: true,
        },
      ],
      SubtitleProfiles: [
        { Format: 'vtt', Method: 'External' },
        { Format: 'srt', Method: 'External' },
        { Format: 'ass', Method: 'External' },
        { Format: 'ssa', Method: 'External' },
        { Format: 'subrip', Method: 'External' },
      ],
      CodecProfiles: [
        {
          Type: 'Video',
          Codec: 'h264',
          Conditions: [{ Condition: 'LessThanEqual', Property: 'VideoLevel', Value: '52', IsRequired: false }],
        },
        {
          Type: 'VideoAudio',
          Codec: 'aac',
          Conditions: [{ Condition: 'LessThanEqual', Property: 'AudioChannels', Value: '6', IsRequired: false }],
        },
      ],
    },
  };

  const res = await fetch(`${base}/Items/${itemId}/PlaybackInfo`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: jellyfinAuthHeader(state.jellyfinToken),
    },
    body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`PlaybackInfo failed (HTTP ${res.status})`);
  const data = await res.json();
  const playSessionId = data.PlaySessionId || 'win-' + Date.now();
  const sources = data.MediaSources || [];
  const src = sources.find((s) => s.Id === mediaSourceId) || sources[0];

  let streamURL = '';
  let isHLS = true;
  if (src?.TranscodingUrl) {
    streamURL = src.TranscodingUrl.startsWith('http') ? src.TranscodingUrl : `${base}${src.TranscodingUrl}`;
  } else if (src?.SupportsDirectPlay) {
    streamURL = `${base}/Videos/${itemId}/stream?Static=true&MediaSourceId=${src.Id}&ApiKey=${state.jellyfinToken}`;
    isHLS = false;
  } else {
    streamURL = `${base}/videos/${itemId}/master.m3u8?MediaSourceId=${mediaSourceId || itemId}&DeviceId=${state.deviceId}&ApiKey=${state.jellyfinToken}&PlaySessionId=${playSessionId}&VideoCodec=h264&AudioCodec=aac&SegmentContainer=mp4&MinSegments=2&TranscodingMaxAudioChannels=6`;
  }

  return { streamURL, isHLS, playSessionId, mediaSourceId: src?.Id || mediaSourceId || itemId, deviceId: state.deviceId };
});

function activePlayNowBase() {
  try {
    const u = new URL(activeRoute === 'remote' ? normalizeURL(state.remoteJellyfinURL) : normalizeURL(state.localJellyfinURL));
    u.port = activeRoute === 'remote' ? '10000' : '8097';
    u.pathname = '';
    return u.toString().replace(/\/$/, '');
  } catch (_) {
    return 'http://192.168.0.64:8097';
  }
}

// PlayNow Sequential Streamer Status
ipcMain.handle('playnow:status', async () => {
  if (!state.jellyfinToken) return { items: [], baseURL: '' };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/status?api_key=${encodeURIComponent(state.jellyfinToken)}`);
    if (!r.ok) return { items: [], baseURL: base };
    const data = await r.json();
    const items = (data.items || []).map((it) => ({
      ...it,
      streamURL: it.streamPath ? `${base}${it.streamPath}?api_key=${encodeURIComponent(state.jellyfinToken)}` : null,
    }));
    return { items, baseURL: base };
  } catch (_) {
    return { items: [], baseURL: base };
  }
});

// Cross-Device Live Handoff
ipcMain.handle('handoff:current', async () => {
  if (!state.jellyfinToken) return { active: null };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/handoff/current?api_key=${encodeURIComponent(state.jellyfinToken)}`);
    if (!r.ok) return { active: null };
    const data = await r.json();
    if (data.active && data.active.deviceId === state.deviceId) return { active: null };
    return data;
  } catch (_) {
    return { active: null };
  }
});

ipcMain.handle('handoff:heartbeat', async (_, payload) => {
  if (!state.jellyfinToken) return { ok: false, shouldPause: false };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/handoff/heartbeat?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        ...payload,
        deviceId: state.deviceId,
        deviceName: 'Windows PC',
        platform: 'windows',
      }),
    });
    if (!r.ok) return { ok: false, shouldPause: false };
    return await r.json();
  } catch (_) {
    return { ok: false, shouldPause: false };
  }
});

ipcMain.handle('handoff:takeover', async (_, opts = {}) => {
  if (!state.jellyfinToken) return { ok: false };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/handoff/takeover?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        deviceId: state.deviceId,
        deviceName: 'Windows PC',
        platform: 'windows',
        reuseStream: !!opts.reuseStream,
      }),
    });
    if (!r.ok) return { ok: false };
    return await r.json();
  } catch (_) {
    return { ok: false };
  }
});

ipcMain.handle('handoff:clear', async () => {
  if (!state.jellyfinToken) return { ok: false };
  const base = activePlayNowBase();
  try {
    await fetch(`${base}/api/handoff/clear?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ deviceId: state.deviceId }),
    });
    return { ok: true };
  } catch (_) {
    return { ok: false };
  }
});

// Embedded mpv Direct Play IPC
ipcMain.handle('mpv:isAvailable', () => !!mpvController?.isAvailable());
ipcMain.handle('mpv:play', async (_, opts) => {
  if (!mpvController) throw new Error('mpv controller unavailable');
  return mpvController.play(opts);
});
ipcMain.handle('mpv:cmd', (_, { action, value }) => {
  mpvController?.command(action, value);
});
ipcMain.handle('mpv:stop', async () => {
  await mpvController?.stop({ skipNotifyMain: false, preserveEncoding: false });
});

// Optional qBittorrent Live Telemetry
ipcMain.handle('qbit:torrents', async () => {
  if (!state.qbitEnabled || !state.qbitURL || !state.qbitPassword || activeRoute !== 'lan') {
    return [];
  }
  const base = normalizeURL(state.qbitURL);
  const fetchList = async (cookie) => {
    const r = await fetch(`${base}/api/v2/torrents/info`, {
      headers: cookie ? { Cookie: cookie } : {},
    });
    if (!r.ok) return null;
    return r.json();
  };

  try {
    if (state.qbitCookie) {
      const list = await fetchList(state.qbitCookie);
      if (list) return list;
    }
    const login = await fetch(`${base}/api/v2/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: `username=${encodeURIComponent(state.qbitUsername)}&password=${encodeURIComponent(state.qbitPassword)}`,
    });
    if (!login.ok) return [];
    const setCookies = login.headers.getSetCookie ? login.headers.getSetCookie() : [];
    const cookie = setCookies.map((c) => c.split(';')[0]).join('; ');
    if (cookie) saveState({ qbitCookie: cookie });
    return (await fetchList(cookie)) || [];
  } catch (_) {
    return [];
  }
});
