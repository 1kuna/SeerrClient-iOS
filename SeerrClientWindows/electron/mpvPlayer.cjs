// electron/mpvPlayer.cjs
// Hardware-accelerated embedded mpv controller for Windows (RTX NVDEC / D3D11)
// Renders directly inside mainWindow via --wid=<HWND> with a pixel-locked
// transparent BrowserWindow overlay for Kuna Seerr's Liquid Glass controls.

const { BrowserWindow, app } = require('electron');
const { spawn } = require('child_process');
const net = require('net');
const path = require('path');
const fs = require('fs');

function findMpvBinary() {
  const candidates = [
    path.join(process.resourcesPath || '', 'mpv', 'mpv.exe'),
    path.join(__dirname, '..', 'resources', 'mpv', 'mpv.exe'),
  ];
  for (const p of candidates) {
    if (p && fs.existsSync(p)) return p;
  }
  return null;
}

class EmbeddedMpvController {
  constructor({ getMainWindow, getOverlayURL, preloadPath, jellyfinRequest, handoffRequest, getActiveJellyfinBase, getState }) {
    this.getMainWindow = getMainWindow;
    this.getOverlayURL = getOverlayURL;
    this.preloadPath = preloadPath;
    this.jellyfinRequest = jellyfinRequest;
    this.handoffRequest = handoffRequest;
    this.getActiveJellyfinBase = getActiveJellyfinBase;
    this.getState = getState;

    this.proc = null;
    this.socket = null;
    this.overlayWin = null;
    this.active = false;
    this.session = null;
    this.pipeBuf = '';
    this.progressTimer = null;
    this.handoffTimer = null;
    this.boundsHooked = false;

    this.playerState = {
      active: false,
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
      error: '',
    };
  }

  isAvailable() {
    return !!findMpvBinary();
  }

  ensureOverlayWindow() {
    const mainWin = this.getMainWindow();
    if (!mainWin || mainWin.isDestroyed()) return null;

    if (!this.boundsHooked) {
      this.boundsHooked = true;
      const sync = () => this.syncOverlayBounds();
      mainWin.on('move', sync);
      mainWin.on('resize', sync);
      mainWin.on('maximize', () => setTimeout(sync, 20));
      mainWin.on('unmaximize', () => setTimeout(sync, 20));
      mainWin.on('enter-full-screen', () => {
        this.playerState.isFullscreen = true;
        setTimeout(() => { sync(); this.pushState(); }, 40);
      });
      mainWin.on('leave-full-screen', () => {
        this.playerState.isFullscreen = false;
        setTimeout(() => { sync(); this.pushState(); }, 40);
      });
      mainWin.on('minimize', () => {
        if (this.overlayWin && !this.overlayWin.isDestroyed()) this.overlayWin.hide();
      });
      mainWin.on('restore', () => {
        if (this.active && this.overlayWin && !this.overlayWin.isDestroyed()) {
          this.syncOverlayBounds();
          this.overlayWin.show();
        }
      });
      mainWin.on('closed', () => {
        this.stop({ skipNotifyMain: true, preserveEncoding: false });
      });
    }

    if (this.overlayWin && !this.overlayWin.isDestroyed()) {
      return this.overlayWin;
    }

    const bounds = mainWin.getContentBounds();
    const win = new BrowserWindow({
      parent: mainWin,
      x: bounds.x,
      y: bounds.y,
      width: bounds.width,
      height: bounds.height,
      frame: false,
      transparent: true,
      resizable: false,
      movable: false,
      minimizable: false,
      maximizable: false,
      skipTaskbar: true,
      hasShadow: false,
      show: false,
      backgroundColor: '#00000000',
      webPreferences: {
        preload: this.preloadPath,
        contextIsolation: true,
        nodeIntegration: false,
      },
    });
    win.loadURL(this.getOverlayURL());
    this.overlayWin = win;
    return win;
  }

  syncOverlayBounds() {
    const mainWin = this.getMainWindow();
    if (!mainWin || mainWin.isDestroyed() || !this.overlayWin || this.overlayWin.isDestroyed()) return;
    const b = mainWin.getContentBounds();
    if (b.width > 0 && b.height > 0) {
      this.overlayWin.setBounds(b, false);
    }
  }

  pushState() {
    if (this.overlayWin && !this.overlayWin.isDestroyed()) {
      this.overlayWin.webContents.send('mpv:state', this.playerState);
    }
  }

  sendIpc(commandArr) {
    if (!this.socket || this.socket.destroyed) return;
    try {
      this.socket.write(JSON.stringify({ command: commandArr }) + '\n');
    } catch (_) {}
  }

  async play(opts) {
    const mpvBin = findMpvBinary();
    if (!mpvBin) throw new Error('mpv binary not found');
    const mainWin = this.getMainWindow();
    if (!mainWin || mainWin.isDestroyed()) throw new Error('Main window unavailable');

    if (this.active) {
      await this.stop({ skipNotifyMain: true, preserveEncoding: false });
    }

    const st = this.getState();
    const base = this.getActiveJellyfinBase();
    const itemId = opts.itemId;
    const mediaSourceId = opts.mediaSourceId || itemId;
    const isDirectHLS = !!opts.directHLSURL;
    const streamURL = isDirectHLS
      ? opts.directHLSURL
      : `${base}/Videos/${itemId}/stream?Static=true&MediaSourceId=${encodeURIComponent(mediaSourceId)}&ApiKey=${encodeURIComponent(st.jellyfinToken)}`;

    const resumeSeconds = typeof opts.resumeSeconds === 'number' && opts.resumeSeconds > 1 ? opts.resumeSeconds : 0;
    const initialVol = typeof opts.volume === 'number' ? Math.max(0, Math.min(100, Math.round(opts.volume))) : 25;
    const playSessionId = 'mpv-' + Date.now();

    this.session = {
      itemId,
      mediaSourceId,
      title: opts.title || 'Playing',
      seriesName: opts.seriesName || null,
      playSessionId,
      isDirectHLS,
      streamURL,
    };

    this.playerState = {
      active: true,
      title: opts.seriesName ? `${opts.seriesName} · ${opts.title}` : (opts.title || 'Playing'),
      timePos: resumeSeconds,
      duration: opts.durationSeconds || 0,
      bufferedEnd: resumeSeconds,
      paused: false,
      buffering: true,
      volume: initialVol,
      muted: initialVol === 0,
      isFullscreen: mainWin.isFullScreen(),
      tracks: [],
      sid: 'no',
      error: '',
    };

    const hwndBuf = mainWin.getNativeWindowHandle();
    const wid = process.arch === 'x64' ? hwndBuf.readBigInt64LE(0).toString() : String(hwndBuf.readInt32LE(0));
    const pipePath = `\\\\.\\pipe\\kuna-mpv-${process.pid}-${Date.now()}`;

    const args = [
      `--wid=${wid}`,
      `--input-ipc-server=${pipePath}`,
      '--no-osc',
      '--no-osd-bar',
      '--no-input-default-bindings',
      '--hwdec=auto-safe',
      '--vo=gpu',
      '--gpu-api=d3d11',
      '--keep-open=yes',
      '--cache=yes',
      '--demuxer-max-bytes=150MiB',
      '--demuxer-max-back-bytes=100MiB',
      '--demuxer-readahead-secs=30',
      `--volume=${initialVol}`,
      '--sid=no',
      '--force-window=immediate',
      '--background-color=#000000',
    ];
    if (resumeSeconds > 1) {
      args.push(`--start=${resumeSeconds.toFixed(2)}`);
    }
    // Load external subtitles if provided by Jellyfin
    if (Array.isArray(opts.externalSubs)) {
      for (const subUrl of opts.externalSubs.slice(0, 6)) {
        args.push(`--sub-file=${subUrl}`);
      }
    }
    args.push(streamURL);

    this.active = true;
    const overlay = this.ensureOverlayWindow();
    if (overlay) {
      this.syncOverlayBounds();
      overlay.show();
      overlay.focus();
      this.pushState();
    }

    const proc = spawn(mpvBin, args, { stdio: 'ignore', windowsHide: true });
    this.proc = proc;
    proc.on('exit', () => {
      if (this.proc === proc && this.active) {
        this.stop({ skipNotifyMain: false, preserveEncoding: false });
      }
    });

    this.connectPipe(pipePath);

    // Report playback start to Jellyfin
    if (!isDirectHLS) {
      this.jellyfinRequest({
        method: 'POST',
        path: '/Sessions/Playing',
        body: {
          ItemId: itemId,
          MediaSourceId: mediaSourceId,
          PlaySessionId: playSessionId,
          CanSeek: true,
          PlayMethod: 'DirectPlay',
        },
      }).catch(() => {});

      // 10s Jellyfin watch progress sync
      this.progressTimer = setInterval(() => {
        if (!this.active || !this.session) return;
        const t = this.playerState.timePos || 0;
        if (t <= 0) return;
        this.jellyfinRequest({
          method: 'POST',
          path: '/Sessions/Playing/Progress',
          body: {
            ItemId: this.session.itemId,
            MediaSourceId: this.session.mediaSourceId,
            PlaySessionId: this.session.playSessionId,
            PositionTicks: Math.floor(t * 10_000_000),
            IsPaused: !!this.playerState.paused,
          },
        }).catch(() => {});
      }, 10000);

      // 2s Live Handoff heartbeat + auto-pause when another device takes over
      let firstBeat = true;
      const sendBeat = async () => {
        if (!this.active || !this.session) return;
        const res = await this.handoffRequest('heartbeat', {
          itemId: this.session.itemId,
          mediaSourceId: this.session.mediaSourceId,
          title: this.session.title,
          seriesName: this.session.seriesName,
          positionSeconds: this.playerState.timePos || 0,
          durationSeconds: this.playerState.duration || 0,
          isPlaying: !this.playerState.paused,
          streamURL: this.session.streamURL,
          streamCodec: 'direct',
          force: firstBeat,
        }).catch(() => ({ shouldPause: false }));
        firstBeat = false;
        if (res?.shouldPause && this.active) {
          this.stop({ skipNotifyMain: false, preserveEncoding: true });
        }
      };
      sendBeat();
      this.handoffTimer = setInterval(sendBeat, 2000);
    }

    return { ok: true };
  }

  connectPipe(pipePath, attempt = 0) {
    if (!this.active || attempt > 100) return;
    const sock = net.connect(pipePath);
    sock.on('connect', () => {
      if (!this.active) { sock.destroy(); return; }
      this.socket = sock;
      this.pipeBuf = '';
      const props = [
        [1, 'time-pos'],
        [2, 'duration'],
        [3, 'pause'],
        [4, 'core-idle'],
        [5, 'paused-for-cache'],
        [6, 'track-list'],
        [7, 'sid'],
        [8, 'volume'],
        [9, 'mute'],
        [10, 'demuxer-cache-time'],
      ];
      for (const [id, name] of props) {
        this.sendIpc(['observe_property', id, name]);
      }
    });
    sock.on('data', (chunk) => {
      this.pipeBuf += chunk.toString('utf8');
      let nl;
      while ((nl = this.pipeBuf.indexOf('\n')) !== -1) {
        const line = this.pipeBuf.slice(0, nl).trim();
        this.pipeBuf = this.pipeBuf.slice(nl + 1);
        if (!line) continue;
        try {
          const msg = JSON.parse(line);
          if (msg.event === 'property-change') {
            this.handlePropertyChange(msg.name, msg.data);
          } else if (msg.event === 'playback-restart') {
            this.playerState.buffering = false;
            this.pushState();
          }
        } catch (_) {}
      }
    });
    sock.on('error', () => {
      sock.destroy();
      if (this.active && !this.socket) {
        setTimeout(() => this.connectPipe(pipePath, attempt + 1), 40);
      }
    });
  }

  handlePropertyChange(name, data) {
    let changed = true;
    switch (name) {
      case 'time-pos':
        if (typeof data === 'number' && Number.isFinite(data)) {
          this.playerState.timePos = data;
          if (data > 0) this.playerState.buffering = false;
        }
        break;
      case 'duration':
        if (typeof data === 'number' && Number.isFinite(data)) this.playerState.duration = data;
        break;
      case 'pause':
        if (typeof data === 'boolean') this.playerState.paused = data;
        break;
      case 'paused-for-cache':
        if (typeof data === 'boolean') this.playerState.buffering = data;
        break;
      case 'core-idle':
        if (typeof data === 'boolean' && !this.playerState.paused) {
          this.playerState.buffering = data;
        }
        break;
      case 'track-list':
        if (Array.isArray(data)) {
          this.playerState.tracks = data
            .filter((t) => t.type === 'sub')
            .map((t) => ({
              id: t.id,
              label: t.title || (t.lang ? t.lang.toUpperCase() : `Track ${t.id}`),
              lang: t.lang || '',
            }));
        }
        break;
      case 'sid':
        this.playerState.sid = data === false || data == null ? 'no' : data;
        break;
      case 'volume':
        if (typeof data === 'number') this.playerState.volume = Math.round(data);
        break;
      case 'mute':
        if (typeof data === 'boolean') this.playerState.muted = data;
        break;
      case 'demuxer-cache-time':
        if (typeof data === 'number' && Number.isFinite(data)) this.playerState.bufferedEnd = data;
        break;
      default:
        changed = false;
    }
    if (changed) this.pushState();
  }

  command(action, value) {
    if (!this.active) return;
    const mainWin = this.getMainWindow();
    switch (action) {
      case 'togglePause':
        this.sendIpc(['cycle', 'pause']);
        break;
      case 'seekAbsolute':
        if (typeof value === 'number' && Number.isFinite(value)) {
          this.playerState.timePos = value;
          this.pushState();
          this.sendIpc(['seek', value, 'absolute']);
        }
        break;
      case 'seekRelative':
        if (typeof value === 'number' && Number.isFinite(value)) {
          this.sendIpc(['seek', value, 'relative']);
        }
        break;
      case 'setVolume':
        if (typeof value === 'number') {
          const v = Math.max(0, Math.min(100, Math.round(value)));
          this.playerState.volume = v;
          this.playerState.muted = v === 0;
          this.sendIpc(['set_property', 'volume', v]);
          this.sendIpc(['set_property', 'mute', v === 0]);
          this.pushState();
        }
        break;
      case 'toggleMute':
        this.sendIpc(['cycle', 'mute']);
        break;
      case 'setSid':
        this.sendIpc(['set_property', 'sid', value === 'no' ? 'no' : Number(value)]);
        break;
      case 'toggleFullscreen':
        if (mainWin && !mainWin.isDestroyed()) {
          mainWin.setFullScreen(!mainWin.isFullScreen());
        }
        break;
      case 'minimize':
        if (mainWin && !mainWin.isDestroyed()) mainWin.minimize();
        break;
      case 'maximize':
        if (mainWin && !mainWin.isDestroyed()) {
          mainWin.isMaximized() ? mainWin.unmaximize() : mainWin.maximize();
        }
        break;
      case 'moveBy':
        if (mainWin && !mainWin.isDestroyed() && value && !mainWin.isFullScreen()) {
          if (mainWin.isMaximized()) mainWin.unmaximize();
          const [x, y] = mainWin.getPosition();
          mainWin.setPosition(Math.round(x + value.dx), Math.round(y + value.dy), false);
          this.syncOverlayBounds();
        }
        break;
      case 'close':
        this.stop({ skipNotifyMain: false, preserveEncoding: false });
        break;
    }
  }

  async stop({ skipNotifyMain = false, preserveEncoding = false } = {}) {
    if (!this.active && !this.proc) return;
    this.active = false;
    if (this.progressTimer) { clearInterval(this.progressTimer); this.progressTimer = null; }
    if (this.handoffTimer) { clearInterval(this.handoffTimer); this.handoffTimer = null; }

    const sess = this.session;
    const finalPos = this.playerState.timePos || 0;
    this.session = null;

    try { this.sendIpc(['quit']); } catch (_) {}
    if (this.socket) { try { this.socket.destroy(); } catch (_) {} this.socket = null; }
    const p = this.proc;
    this.proc = null;
    if (p) {
      setTimeout(() => { try { p.kill(); } catch (_) {} }, 150);
    }

    if (this.overlayWin && !this.overlayWin.isDestroyed()) {
      this.overlayWin.hide();
    }
    const mainWin = this.getMainWindow();
    if (mainWin && !mainWin.isDestroyed()) {
      if (mainWin.isFullScreen()) mainWin.setFullScreen(false);
      mainWin.focus();
    }

    // Await Jellyfin stop report (capped at 1.2s) so Continue Watching updates immediately
    if (sess && !sess.isDirectHLS) {
      const reqs = preserveEncoding
        ? [
            this.jellyfinRequest({
              method: 'POST',
              path: '/Sessions/Playing/Progress',
              body: {
                ItemId: sess.itemId,
                MediaSourceId: sess.mediaSourceId,
                PlaySessionId: sess.playSessionId,
                PositionTicks: Math.floor(finalPos * 10_000_000),
                IsPaused: true,
              },
            }).catch(() => {}),
          ]
        : [
            this.handoffRequest('clear', {}).catch(() => {}),
            this.jellyfinRequest({
              method: 'POST',
              path: '/Sessions/Playing/Stopped',
              body: {
                ItemId: sess.itemId,
                MediaSourceId: sess.mediaSourceId,
                PlaySessionId: sess.playSessionId,
                PositionTicks: Math.floor(finalPos * 10_000_000),
              },
            }).catch(() => {}),
          ];
      await Promise.race([
        Promise.all(reqs),
        new Promise((r) => setTimeout(r, 1200)),
      ]);
    }

    if (!skipNotifyMain && mainWin && !mainWin.isDestroyed()) {
      mainWin.webContents.send('mpv:closed', { finalPos });
    }
  }
}

module.exports = { EmbeddedMpvController, findMpvBinary };
