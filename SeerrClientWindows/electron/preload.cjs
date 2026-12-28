// electron/preload.cjs
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('kunaAPI', {
  win: {
    minimize: () => ipcRenderer.invoke('win:minimize'),
    maximize: () => ipcRenderer.invoke('win:maximize'),
    close: () => ipcRenderer.invoke('win:close'),
    isMaximized: () => ipcRenderer.invoke('win:isMaximized'),
  },
  state: {
    get: () => ipcRenderer.invoke('state:get'),
    update: (patch) => ipcRenderer.invoke('state:update', patch),
    resolveRoute: () => ipcRenderer.invoke('route:resolve'),
  },
  auth: {
    signIn: (creds) => ipcRenderer.invoke('auth:signIn', creds),
    signOut: () => ipcRenderer.invoke('auth:signOut'),
  },
  seerr: (opts) => ipcRenderer.invoke('seerr:request', opts),
  jellyfin: (opts) => ipcRenderer.invoke('jellyfin:request', opts),
  resolvePlayback: (opts) => ipcRenderer.invoke('jellyfin:resolvePlayback', opts),
  playNowStatus: () => ipcRenderer.invoke('playnow:status'),
  handoff: {
    current: () => ipcRenderer.invoke('handoff:current'),
    heartbeat: (payload) => ipcRenderer.invoke('handoff:heartbeat', payload),
    takeover: (opts) => ipcRenderer.invoke('handoff:takeover', opts),
    clear: () => ipcRenderer.invoke('handoff:clear'),
  },
  mpv: {
    isAvailable: () => ipcRenderer.invoke('mpv:isAvailable'),
    play: (opts) => ipcRenderer.invoke('mpv:play', opts),
    cmd: (action, value) => ipcRenderer.invoke('mpv:cmd', { action, value }),
    stop: () => ipcRenderer.invoke('mpv:stop'),
    onState: (cb) => {
      const fn = (_, st) => cb(st);
      ipcRenderer.on('mpv:state', fn);
      return () => ipcRenderer.removeListener('mpv:state', fn);
    },
    onClosed: (cb) => {
      const fn = (_, info) => cb(info);
      ipcRenderer.on('mpv:closed', fn);
      return () => ipcRenderer.removeListener('mpv:closed', fn);
    },
  },
  qbitTorrents: () => ipcRenderer.invoke('qbit:torrents'),
  openExternal: (url) => ipcRenderer.invoke('shell:openExternal', url),
});
