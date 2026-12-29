// electron/preload.cjs
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('kunaAPI', {
  win: {
    minimize: () => ipcRenderer.invoke('win:minimize'),
    maximize: () => ipcRenderer.invoke('win:maximize'),
    close: () => ipcRenderer.invoke('win:close'),
    isMaximized: () => ipcRenderer.invoke('win:isMaximized'),
    setFullScreen: (flag) => ipcRenderer.invoke('win:setFullScreen', !!flag),
    isFullScreen: () => ipcRenderer.invoke('win:isFullScreen'),
    onFullscreenChange: (cb) => {
      const listener = (_, isFs) => cb(!!isFs);
      ipcRenderer.on('win:fullscreen-changed', listener);
      return () => ipcRenderer.removeListener('win:fullscreen-changed', listener);
    },
    onCursorMove: (cb) => {
      const listener = (_, pt) => cb(pt);
      ipcRenderer.on('win:cursor-moved', listener);
      return () => ipcRenderer.removeListener('win:cursor-moved', listener);
    },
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
  prefetchHeader: (url) => ipcRenderer.invoke('jellyfin:prefetchHeader', url),
  deleteFromLibrary: (payload) => ipcRenderer.invoke('library:delete', payload),
  playNowStatus: () => ipcRenderer.invoke('playnow:status'),
  savePlayNowProgress: (payload) => ipcRenderer.invoke('playnow:saveProgress', payload),
  downloadEpisodes: (payload) => ipcRenderer.invoke('tv:downloadEpisodes', payload),
  handoff: {
    current: () => ipcRenderer.invoke('handoff:current'),
    heartbeat: (payload) => ipcRenderer.invoke('handoff:heartbeat', payload),
    takeover: (opts) => ipcRenderer.invoke('handoff:takeover', opts),
    clear: () => ipcRenderer.invoke('handoff:clear'),
  },
  qbitTorrents: () => ipcRenderer.invoke('qbit:torrents'),
  openExternal: (url) => ipcRenderer.invoke('shell:openExternal', url),
});
