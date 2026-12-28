// electron/mpvPlayer.cjs
// Hardware-accelerated native mpv + uosc Direct Play controller for Windows.
// Launches mpv as a frameless native D3D11/NVDEC window (zero Chromium DirectComposition
// Z-order conflicts!) at Kuna Seerr's exact window geometry, syncing watch progress,
// volume, and cross-device Live Handoff seamlessly over mpv's JSON IPC pipe.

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
  constructor({ getMainWindow, jellyfinRequest, handoffRequest, getActiveJellyfinBase, getState, saveState }) {
    this.getMainWindow = getMainWindow;
    this.jellyfinRequest = jellyfinRequest;
    this.handoffRequest = handoffRequest;
    this.getActiveJellyfinBase = getActiveJellyfinBase;
    this.getState = getState;
    this.saveState = saveState;

    this.proc = null;
    this.socket = null;
    this.active = false;
    this.session = null;
    this.pipeBuf = '';
    this.progressTimer = null;
    this.handoffTimer = null;
    this.lastTimePos = 0;
    this.lastDuration = 0;
    this.lastPaused = false;
  }

  isAvailable() {
    return !!findMpvBinary();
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
    const savedVol = typeof st.playerVolume === 'number' ? st.playerVolume : (typeof opts.volume === 'number' ? opts.volume : 25);
    const initialVol = Math.max(0, Math.min(100, Math.round(savedVol)));
    const playSessionId = 'mpv-' + Date.now();
    const displayTitle = opts.seriesName ? `${opts.seriesName} · ${opts.title}` : (opts.title || 'Kuna Seerr');

    this.session = {
      itemId,
      mediaSourceId,
      title: opts.title || 'Playing',
      seriesName: opts.seriesName || null,
      playSessionId,
      isDirectHLS,
      streamURL,
    };
    this.lastTimePos = resumeSeconds;
    this.lastDuration = opts.durationSeconds || 0;
    this.lastPaused = false;

    const bounds = mainWin.getBounds();
    const pipePath = `\\\\.\\pipe\\kuna-mpv-${process.pid}-${Date.now()}`;
    const args = [
      `--input-ipc-server=${pipePath}`,
      `--title=${displayTitle} — Kuna Seerr`,
      `--force-media-title=${displayTitle}`,
      `--volume=${initialVol}`,
      '--force-window=immediate',
    ];
    if (mainWin.isMaximized()) {
      args.push('--window-maximized=yes');
    } else if (bounds.x >= 0 && bounds.y >= 0) {
      args.push(`--geometry=${bounds.width}x${bounds.height}+${bounds.x}+${bounds.y}`);
    } else {
      args.push(`--autofit=${bounds.width}x${bounds.height}`);
    }
    if (resumeSeconds > 1) {
      args.push(`--start=${resumeSeconds.toFixed(2)}`);
    }
    if (Array.isArray(opts.externalSubs)) {
      for (const subUrl of opts.externalSubs.slice(0, 6)) {
        args.push(`--sub-file=${subUrl}`);
      }
    }
    args.push(streamURL);

    this.active = true;
    // Hide the main library window while watching; it pops right back when mpv exits
    mainWin.hide();

    const proc = spawn(mpvBin, args, { stdio: 'ignore' });
    this.proc = proc;
    proc.on('exit', () => {
      if (this.proc === proc && this.active) {
        this.stop({ skipNotifyMain: false, preserveEncoding: false });
      }
    });

    this.connectPipe(pipePath);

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

      this.progressTimer = setInterval(() => {
        if (!this.active || !this.session) return;
        const t = this.lastTimePos || 0;
        if (t <= 0) return;
        this.jellyfinRequest({
          method: 'POST',
          path: '/Sessions/Playing/Progress',
          body: {
            ItemId: this.session.itemId,
            MediaSourceId: this.session.mediaSourceId,
            PlaySessionId: this.session.playSessionId,
            PositionTicks: Math.floor(t * 10_000_000),
            IsPaused: !!this.lastPaused,
          },
        }).catch(() => {});
      }, 10000);

      let firstBeat = true;
      const sendBeat = async () => {
        if (!this.active || !this.session) return;
        const res = await this.handoffRequest('heartbeat', {
          itemId: this.session.itemId,
          mediaSourceId: this.session.mediaSourceId,
          title: this.session.title,
          seriesName: this.session.seriesName,
          positionSeconds: this.lastTimePos || 0,
          durationSeconds: this.lastDuration || 0,
          isPlaying: !this.lastPaused,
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
      this.sendIpc(['observe_property', 1, 'time-pos']);
      this.sendIpc(['observe_property', 2, 'duration']);
      this.sendIpc(['observe_property', 3, 'pause']);
      this.sendIpc(['observe_property', 4, 'volume']);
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
            if (msg.name === 'time-pos' && typeof msg.data === 'number' && Number.isFinite(msg.data) && msg.data > 0) {
              this.lastTimePos = msg.data;
            } else if (msg.name === 'duration' && typeof msg.data === 'number' && Number.isFinite(msg.data)) {
              this.lastDuration = msg.data;
            } else if (msg.name === 'pause' && typeof msg.data === 'boolean') {
              this.lastPaused = msg.data;
            } else if (msg.name === 'volume' && typeof msg.data === 'number' && Number.isFinite(msg.data)) {
              this.saveState?.({ playerVolume: Math.max(0, Math.min(100, Math.round(msg.data))) });
            }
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

  command(action) {
    if (action === 'close') {
      this.stop({ skipNotifyMain: false, preserveEncoding: false });
    }
  }

  async stop({ skipNotifyMain = false, preserveEncoding = false } = {}) {
    if (!this.active && !this.proc) return;
    this.active = false;
    if (this.progressTimer) { clearInterval(this.progressTimer); this.progressTimer = null; }
    if (this.handoffTimer) { clearInterval(this.handoffTimer); this.handoffTimer = null; }

    const sess = this.session;
    const finalPos = this.lastTimePos || 0;
    this.session = null;

    try { this.sendIpc(['quit']); } catch (_) {}
    if (this.socket) { try { this.socket.destroy(); } catch (_) {} this.socket = null; }
    const p = this.proc;
    this.proc = null;
    if (p) {
      setTimeout(() => { try { p.kill(); } catch (_) {} }, 150);
    }

    // Await Jellyfin stop report (capped at 1.2s) so Continue Watching updates immediately before showing mainWindow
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

    const mainWin = this.getMainWindow();
    if (mainWin && !mainWin.isDestroyed()) {
      mainWin.show();
      mainWin.focus();
      if (!skipNotifyMain) {
        mainWin.webContents.send('mpv:closed', { finalPos });
      }
    }
  }
}

module.exports = { EmbeddedMpvController, findMpvBinary };
