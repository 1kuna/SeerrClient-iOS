// electron/main.cjs
// Kuna Seerr for Windows — Main Process
// Handles frameless Windows 11 Mica glass window, persistent Seerr/Jellyfin/qBit
// credentials, CORS-free API proxying, and automatic LAN <-> Tailscale Funnel routing.

const { app, BrowserWindow, ipcMain, screen } = require('electron');
const path = require('path');
const fs = require('fs');

// Enable hardware 4K 10-bit HEVC (hvc1) + AV1 + H.264 Direct Play inside Chromium <video>
app.commandLine.appendSwitch('enable-features', 'PlatformHEVCDecoderSupport');
app.commandLine.appendSwitch('ignore-gpu-blocklist');
// Prevent Windows DirectComposition MPO video overlays from rendering above our fullscreen HTML HUD controls
app.commandLine.appendSwitch('disable-direct-composition-video-overlays');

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
  deviceId: 'kuna-seerr-win-' + Math.random().toString(36).slice(2, 10),
};

let state = loadState();
let activeRoute = 'lan'; // 'lan' | 'remote'
let mainWindow = null;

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
  let h = `MediaBrowser Client="Cinera Windows", Device="Windows PC", DeviceId="${state.deviceId}", Version="1.1.0"`;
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

let cursorPollTimer = null;
let lastCursorPt = { x: -9999, y: -9999 };
let fsActiveFlag = false;

function startFullscreenCursorWatch() {
  if (cursorPollTimer) return;
  lastCursorPt = screen.getCursorScreenPoint();
  cursorPollTimer = setInterval(() => {
    if (!mainWindow || mainWindow.isDestroyed()) {
      stopFullscreenCursorWatch();
      return;
    }
    if (!fsActiveFlag && !mainWindow.isFullScreen()) return;
    const pt = screen.getCursorScreenPoint();
    const dx = Math.abs(pt.x - lastCursorPt.x);
    const dy = Math.abs(pt.y - lastCursorPt.y);
    if (dx + dy < 3) return;
    lastCursorPt = pt;
    const b = mainWindow.getBounds();
    const winDisp = screen.getDisplayMatching(b);
    const curDisp = screen.getDisplayNearestPoint(pt);
    const insideBounds = pt.x >= b.x && pt.x <= b.x + b.width && pt.y >= b.y && pt.y <= b.y + b.height;
    if (insideBounds || curDisp.id === winDisp.id) {
      mainWindow.webContents.send('win:cursor-moved', pt);
    }
  }, 80);
}

function stopFullscreenCursorWatch() {
  if (cursorPollTimer) {
    clearInterval(cursorPollTimer);
    cursorPollTimer = null;
  }
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1320,
    height: 860,
    minWidth: 960,
    minHeight: 640,
    frame: false,
    titleBarStyle: 'hidden',
    backgroundColor: '#07090f',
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

  mainWindow.on('enter-full-screen', () => {
    fsActiveFlag = true;
    startFullscreenCursorWatch();
    mainWindow?.webContents.send('win:fullscreen-changed', true);
  });
  mainWindow.on('leave-full-screen', () => {
    fsActiveFlag = false;
    stopFullscreenCursorWatch();
    mainWindow?.webContents.send('win:fullscreen-changed', false);
  });

  mainWindow.on('closed', () => {
    stopFullscreenCursorWatch();
    mainWindow = null;
  });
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
ipcMain.handle('win:setFullScreen', (_, flag) => {
  if (!mainWindow) return false;
  const next = !!flag;
  fsActiveFlag = next;
  mainWindow.setFullScreen(next);
  if (next) {
    startFullscreenCursorWatch();
  } else {
    stopFullscreenCursorWatch();
  }
  mainWindow.webContents.send('win:fullscreen-changed', next);
  return mainWindow.isFullScreen();
});
ipcMain.handle('win:isFullScreen', () => mainWindow?.isFullScreen() ?? false);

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

// Jellyfin PlaybackInfo -> Hardware Direct Play (4K HEVC/AV1/H.264 MP4) with instant QSV H.264 HLS fallback
ipcMain.handle('jellyfin:resolvePlayback', async (_, { itemId, mediaSourceId, forceTranscode = false }) => {
  const base = activeJellyfinBase();
  const isRemote = activeRoute === 'remote';
  const maxBitrate = isRemote ? 35000000 : 120000000;

  const directPlayProfiles = forceTranscode
    ? []
    : [
        // Electron 35 + PlatformHEVCDecoderSupport decodes 4K 10-bit HEVC (hvc1), AV1, VP9, and H.264
        // directly on GPU inside <video> with 0% NAS CPU and instant byte-range seeking.
        { Container: 'mp4,m4v,mov,webm', Type: 'Video', VideoCodec: 'hevc,h264,vp9,av1', AudioCodec: 'aac,mp3,opus,flac' },
      ];

  const body = {
    UserId: state.jellyfinUserId,
    MaxStreamingBitrate: maxBitrate,
    AutoOpenLiveStream: true,
    MediaSourceId: mediaSourceId || itemId,
    // Prevent Jellyfin from blocking 20-30s extracting/burning-in embedded MKV subtitle tracks
    SubtitleStreamIndex: -1,
    DeviceProfile: {
      MaxStreamingBitrate: maxBitrate,
      DirectPlayProfiles: directPlayProfiles,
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
          BreakOnNonKeyFrames: false,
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
          Conditions: [{ Condition: 'LessThanEqual', Property: 'AudioChannels', Value: '8', IsRequired: false }],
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

  // Safety check: if Direct Play is offered on a container whose primary audio track is non-Chromium
  // (e.g. EAC3/AC3/DTS without an AAC first track), fall back to HLS so the user never gets silence or commentary.
  const audioStreams = (src?.MediaStreams || []).filter((s) => s.Type === 'Audio');
  const firstAudioCodec = (audioStreams[0]?.Codec || '').toLowerCase();
  const primaryAudioOk = !firstAudioCodec || ['aac', 'mp3', 'opus', 'flac', 'vorbis'].includes(firstAudioCodec);

  if (!forceTranscode && src?.SupportsDirectPlay && !src?.TranscodingUrl && !primaryAudioOk) {
    // Re-request as QSV HLS (or audio-remux HLS) cleanly
    body.DeviceProfile.DirectPlayProfiles = [];
    const fbRes = await fetch(`${base}/Items/${itemId}/PlaybackInfo`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: jellyfinAuthHeader(state.jellyfinToken),
      },
      body: JSON.stringify(body),
    });
    if (fbRes.ok) {
      const fbData = await fbRes.json();
      const fbSrc = (fbData.MediaSources || []).find((s) => s.Id === mediaSourceId) || fbData.MediaSources?.[0];
      if (fbSrc?.TranscodingUrl) {
        const fbUrl = fbSrc.TranscodingUrl.startsWith('http') ? fbSrc.TranscodingUrl : `${base}${fbSrc.TranscodingUrl}`;
        return {
          streamURL: fbUrl,
          isHLS: true,
          playSessionId: fbData.PlaySessionId || playSessionId,
          mediaSourceId: fbSrc.Id || mediaSourceId || itemId,
          mediaStreams: fbSrc.MediaStreams || [],
          deviceId: state.deviceId,
        };
      }
    }
  }

  let streamURL = '';
  let isHLS = true;
  if (src?.TranscodingUrl) {
    streamURL = src.TranscodingUrl.startsWith('http') ? src.TranscodingUrl : `${base}${src.TranscodingUrl}`;
  } else if (src?.SupportsDirectPlay) {
    streamURL = `${base}/Videos/${itemId}/stream?Static=true&MediaSourceId=${src.Id}&ApiKey=${state.jellyfinToken}`;
    isHLS = false;
  } else {
    streamURL = `${base}/videos/${itemId}/master.m3u8?MediaSourceId=${mediaSourceId || itemId}&DeviceId=${state.deviceId}&ApiKey=${state.jellyfinToken}&PlaySessionId=${playSessionId}&VideoCodec=h264&AudioCodec=aac&SegmentContainer=mp4&MinSegments=1&TranscodingMaxAudioChannels=6`;
  }

  return {
    streamURL,
    isHLS,
    playSessionId,
    mediaSourceId: src?.Id || mediaSourceId || itemId,
    mediaStreams: src?.MediaStreams || [],
    deviceId: state.deviceId,
  };
});

// CORS-free text fetch (used for Jellyfin WebVTT subtitles over LAN and Tailscale Funnel)
ipcMain.handle('jellyfin:fetchText', async (_, url) => {
  if (!url || typeof url !== 'string') throw new Error('Invalid subtitle URL');
  const parsed = new URL(url);
  const allowedOrigins = [activeJellyfinBase(), normalizeURL(state.localJellyfinURL), normalizeURL(state.remoteJellyfinURL)]
    .filter(Boolean)
    .map((raw) => {
      try { return new URL(raw).origin; } catch (_) { return ''; }
    })
    .filter(Boolean);
  if (!allowedOrigins.includes(parsed.origin)) {
    throw new Error('Subtitle URL origin does not match configured Jellyfin server');
  }
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 20000);
  try {
    const res = await fetch(url, {
      headers: { Authorization: jellyfinAuthHeader(state.jellyfinToken) },
      signal: ctrl.signal,
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return await res.text();
  } finally {
    clearTimeout(timer);
  }
});

// Lightweight 512 KB range prefetch to warm the MP4 moov atom into NAS RAM cache on hover
ipcMain.handle('jellyfin:prefetchHeader', async (_, url) => {
  if (!url || !url.includes('Static=true')) return { ok: false };
  try {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 2500);
    const res = await fetch(url, {
      headers: { Range: 'bytes=0-524287' },
      signal: ctrl.signal,
    });
    await res.arrayBuffer();
    clearTimeout(t);
    return { ok: res.ok };
  } catch (_) {
    return { ok: false };
  }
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

async function cineraRequest(path, { body, contentType, timeout = 8000 } = {}) {
  if (!state.jellyfinToken) throw new Error('Sign in to use Cinera Server.');
  const url = new URL(activePlayNowBase() + path);
  url.searchParams.set('api_key', state.jellyfinToken);
  let response;
  try {
    response = await fetch(url, {
      method: body === undefined ? 'GET' : 'POST',
      headers: contentType ? { 'Content-Type': contentType } : undefined,
      body,
      signal: AbortSignal.timeout(timeout),
    });
  } catch (_) {
    throw new Error('Could not reach Cinera Server.');
  }
  if (response.status === 404) {
    const error = new Error('This feature is unavailable on this server.');
    error.status = response.status;
    throw error;
  }
  if (response.status === 400) throw new Error('Check that the export matches the selected source.');
  if (response.status === 413) throw new Error('Choose a watch history export no larger than 32 MB.');
  if (!response.ok) throw new Error('Cinera Server could not complete the request.');
  return response.json();
}

ipcMain.handle('cinera:removeFromContinueWatching', async (_, { itemId, tmdbId, title, hash }) => {
  const { jellyfinUserId, jellyfinToken } = state;
  const base = activeJellyfinBase();
  if (typeof itemId !== 'string' || !/^[A-Za-z0-9_-]+$/.test(itemId)) {
    return { ok: false };
  }
  try {
    return await cineraRequest('/api/continue-watching/remove', {
      body: JSON.stringify({ itemId, tmdbId, title, hash }),
      contentType: 'application/json',
    });
  } catch (error) {
    if (error.status !== 404 || itemId === 'playnow' || !base || !jellyfinUserId || !jellyfinToken
        || state.jellyfinToken !== jellyfinToken) return { ok: false };
  }

  const uid = encodeURIComponent(jellyfinUserId);
  const options = {
    method: 'POST',
    headers: {
      Authorization: jellyfinAuthHeader(jellyfinToken),
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ PlaybackPositionTicks: 0, Played: false }),
    signal: AbortSignal.timeout(5000),
  };
  try {
    let response = await fetch(new URL(`${base}/Users/${uid}/Items/${itemId}/UserData`), options);
    if ([404, 405, 501].includes(response.status)) {
      response = await fetch(new URL(`${base}/UserItems/${itemId}/UserData?userId=${uid}`), options);
    }
    return { ok: response.ok };
  } catch (_) {
    return { ok: false };
  }
});

ipcMain.handle('cinera:recommendations', () =>
  cineraRequest('/api/recommendations', { timeout: 25000 })
    .then((data) => ({ ok: true, ...(data || {}), shelves: Array.isArray(data?.shelves) ? data.shelves : [] }))
    .catch(() => ({ ok: false, shelves: [] }))
);

ipcMain.handle('cinera:importHistory', async (_, { provider, content }) => {
  if (!['netflix', 'letterboxd', 'trakt', 'simkl'].includes(provider) || typeof content !== 'string') {
    throw new Error('Choose a supported source and export file.');
  }
  const isCSV = provider === 'netflix' || provider === 'letterboxd';
  try {
    const result = await cineraRequest('/api/import/' + provider, {
      body: content,
      contentType: isCSV ? 'text/csv; charset=utf-8' : 'application/json',
      timeout: 120000,
    });
    return result.ok ? result : { error: 'Watch history could not be imported.' };
  } catch (error) {
    return { error: error instanceof SyntaxError ? 'Watch history could not be imported.' : error.message };
  }
});

ipcMain.handle('cinera:importRuns', () =>
  cineraRequest('/api/import/runs').catch(() => ({ runs: [] }))
);

let devicePrefsWrite = Promise.resolve();
ipcMain.handle('cinera:saveDevicePrefs', (_, { hdr }) => {
  if (!['on', 'off', 'auto'].includes(hdr)) return null;
  const token = state.jellyfinToken;
  devicePrefsWrite = devicePrefsWrite.then(() => {
    if (state.jellyfinToken !== token) return null;
    return cineraRequest('/api/preferences/device', {
      body: JSON.stringify({ deviceId: state.deviceId, hdr }),
      contentType: 'application/json',
      timeout: 4000,
    }).catch(() => null);
  });
  return devicePrefsWrite;
});

ipcMain.handle('cinera:getDevicePrefs', () =>
  cineraRequest('/api/preferences/device?deviceId=' + encodeURIComponent(state.deviceId), { timeout: 4000 })
    .catch(() => null)
);

// PlayNow Sequential Streamer Status + Completed Hints + Saved PlayNow Progress
ipcMain.handle('playnow:status', async () => {
  if (!state.jellyfinToken) return { items: [], completedNames: [], completedTmdbIds: [], playNowProgress: {}, baseURL: '' };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/status?api_key=${encodeURIComponent(state.jellyfinToken)}`);
    if (!r.ok) return { items: [], completedNames: [], completedTmdbIds: [], playNowProgress: {}, baseURL: base };
    const data = await r.json();
    const items = (data.items || []).map((it) => ({
      ...it,
      streamURL: it.streamPath ? `${base}${it.streamPath}?api_key=${encodeURIComponent(state.jellyfinToken)}` : null,
    }));
    return {
      items,
      completedNames: data.completedNames || [],
      completedTmdbIds: data.completedTmdbIds || [],
      playNowProgress: data.playNowProgress || {},
      baseURL: base,
    };
  } catch (_) {
    return { items: [], completedNames: [], completedTmdbIds: [], playNowProgress: {}, baseURL: base };
  }
});

ipcMain.handle('playnow:saveProgress', async (_, payload) => {
  if (!state.jellyfinToken) return { ok: false };
  const base = activePlayNowBase();
  try {
    await fetch(`${base}/api/playnow/progress?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload || {}),
    });
    return { ok: true };
  } catch (_) {
    return { ok: false };
  }
});

// Download specific TV episodes via Sonarr EpisodeSearch
async function downloadTV(endpoint, payload) {
  if (!state.jellyfinToken) throw new Error('Not signed in');
  const base = activePlayNowBase();
  const r = await fetch(`${base}/api/tv/${endpoint}?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload || {}),
  });
  const data = await r.json().catch(() => ({}));
  if (endpoint === 'download-show' && r.status === 404 && data.error === 'not_found') return { unsupported: true };
  if (!r.ok || data.ok === false) {
    throw new Error(data.error || `Episode download failed (HTTP ${r.status})`);
  }
  return data;
}
ipcMain.handle('tv:downloadShow', (_, payload) => downloadTV('download-show', payload));
ipcMain.handle('tv:downloadEpisodes', (_, payload) => downloadTV('download-episodes', payload));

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

// Watch History & Mark as Watched (persisted in Cinera Server watch_history.jsonl)
ipcMain.handle('history:get', async () => {
  if (!state.jellyfinToken) return { entries: [], watchedTmdbIds: [] };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/history?api_key=${encodeURIComponent(state.jellyfinToken)}`);
    if (!r.ok) return { entries: [], watchedTmdbIds: [] };
    return await r.json();
  } catch (_) {
    return { entries: [], watchedTmdbIds: [] };
  }
});

ipcMain.handle('history:setRating', async (_, { tmdbId, mediaType, title, tier }) => {
  try {
    return await cineraRequest('/api/history/rating', {
      contentType: 'application/json',
      body: JSON.stringify({ tmdbId, mediaType, title, tier }),
    });
  } catch (_) {
    return { ok: false };
  }
});

ipcMain.handle('history:setWatched', async (_, payload) => {
  if (!state.jellyfinToken) return { ok: false };
  const base = activePlayNowBase();
  try {
    const r = await fetch(`${base}/api/history/watched?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload || {}),
    });
    if (!r.ok) return { ok: false };
    return await r.json();
  } catch (_) {
    return { ok: false };
  }
});

// Remove movie/show from NAS Library (Radarr/Sonarr + qBittorrent + Seerr + Jellyfin refresh)
ipcMain.handle('library:delete', async (_, payload) => {
  if (!state.jellyfinToken) throw new Error('Not signed in to Jellyfin');
  const base = activePlayNowBase();
  const r = await fetch(`${base}/api/library/delete?api_key=${encodeURIComponent(state.jellyfinToken)}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload || {}),
  });
  if (!r.ok) {
    const txt = await r.text().catch(() => '');
    throw new Error(`Delete failed (HTTP ${r.status}): ${txt.slice(0, 140)}`);
  }
  return r.json();
});

// Optional LAN telemetry for installs with qBittorrent settings saved by earlier versions.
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
