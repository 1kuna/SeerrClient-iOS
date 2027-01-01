// electron/preload.cjs
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('kunaAPI', {
  win: {
    minimize: () => ipcRenderer.invoke('win:minimize'),
    maximize: () => ipcRenderer.invoke('win:maximize'),
    close: () => ipcRenderer.invoke('win:close'),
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
  },
  auth: {
    signIn: (creds) => ipcRenderer.invoke('auth:signIn', creds),
    signOut: () => ipcRenderer.invoke('auth:signOut'),
  },
  seerr: (opts) => ipcRenderer.invoke('seerr:request', opts),
  jellyfin: (opts) => ipcRenderer.invoke('jellyfin:request', opts),
  fetchSubtitle: (url) => ipcRenderer.invoke('jellyfin:fetchText', url),
  resolvePlayback: (opts) => ipcRenderer.invoke('jellyfin:resolvePlayback', opts),
  prefetchHeader: (url) => ipcRenderer.invoke('jellyfin:prefetchHeader', url),
  deleteFromLibrary: (payload) => ipcRenderer.invoke('library:delete', payload),
  cinera: {
    removeFromContinueWatching: (payload) => ipcRenderer.invoke('cinera:removeFromContinueWatching', payload),
    recommendations: () => ipcRenderer.invoke('cinera:recommendations'),
    importHistory: (payload) => ipcRenderer.invoke('cinera:importHistory', payload),
    importRuns: () => ipcRenderer.invoke('cinera:importRuns'),
    saveDevicePrefs: (payload) => ipcRenderer.invoke('cinera:saveDevicePrefs', payload),
    getDevicePrefs: () => ipcRenderer.invoke('cinera:getDevicePrefs'),
  },
  history: {
    get: () => ipcRenderer.invoke('history:get'),
    setWatched: (payload) => ipcRenderer.invoke('history:setWatched', payload),
    setRating: (payload) => ipcRenderer.invoke('history:setRating', payload),
  },
  playNowStatus: () => ipcRenderer.invoke('playnow:status'),
  savePlayNowProgress: (payload) => ipcRenderer.invoke('playnow:saveProgress', payload),
  downloadShow: (payload) => ipcRenderer.invoke('tv:downloadShow', payload),
  downloadEpisodes: (payload) => ipcRenderer.invoke('tv:downloadEpisodes', payload),
  handoff: {
    current: () => ipcRenderer.invoke('handoff:current'),
    heartbeat: (payload) => ipcRenderer.invoke('handoff:heartbeat', payload),
    takeover: (opts) => ipcRenderer.invoke('handoff:takeover', opts),
    clear: () => ipcRenderer.invoke('handoff:clear'),
  },
  qbitTorrents: () => ipcRenderer.invoke('qbit:torrents'),
});
