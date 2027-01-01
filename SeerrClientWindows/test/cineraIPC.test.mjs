import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const main = readFileSync(new URL('../electron/main.cjs', import.meta.url), 'utf8');
const preload = readFileSync(new URL('../electron/preload.cjs', import.meta.url), 'utf8');

function loadBridge(fetch) {
  const handlers = new Map();
  let api;
  const electron = {
    app: {
      commandLine: { appendSwitch() {} },
      getPath: () => '/fixture',
      whenReady: () => ({ then() {} }),
      on() {},
    },
    ipcMain: { handle: (channel, handler) => handlers.set(channel, handler) },
    ipcRenderer: { invoke: (channel, ...args) => handlers.get(channel)(null, ...args) },
    contextBridge: { exposeInMainWorld: (_, value) => { api = value; } },
  };
  const fs = {
    existsSync: () => true,
    readFileSync: () => JSON.stringify({
      localJellyfinURL: 'http://fixture.invalid:8096',
      jellyfinUserId: 'fixture-user',
      jellyfinToken: 'fixture+token&more',
      deviceId: 'fixture-device',
    }),
  };
  const modules = { electron, fs, path };
  const require = (name) => modules[name];
  runInNewContext(main, { require, fetch, URL, AbortSignal });
  runInNewContext(preload, { require });
  return api;
}

test('Cinera bridge uses the authenticated gateway and preserves raw watch history exports', async () => {
  const requests = [];
  const { cinera: bridge } = loadBridge(async (url, options) => {
    assert.equal(url.origin, 'http://fixture.invalid:8097');
    assert.equal(url.searchParams.get('api_key'), 'fixture+token&more');
    requests.push([url, options]);
    return Response.json({ ok: true, imported: 2, skipped: 1 });
  });
  await bridge.recommendations();
  const csv = 'Title,Date\n"An Example",01/01/26\n';
  const json = '[{"title":"An Example"}]';
  assert.equal((await bridge.importHistory({ provider: 'netflix', content: csv })).imported, 2);
  await bridge.importHistory({ provider: 'trakt', content: json });
  await bridge.importRuns();
  await Promise.all([bridge.saveDevicePrefs({ hdr: 'on' }), bridge.saveDevicePrefs({ hdr: 'off' })]);
  await bridge.getDevicePrefs();

  assert.deepEqual(requests.map(([url, options]) => [url.pathname, options.method]), [
    ['/api/recommendations', 'GET'],
    ['/api/import/netflix', 'POST'],
    ['/api/import/trakt', 'POST'],
    ['/api/import/runs', 'GET'],
    ['/api/preferences/device', 'POST'],
    ['/api/preferences/device', 'POST'],
    ['/api/preferences/device', 'GET'],
  ]);
  assert.equal(requests[1][1].headers['Content-Type'], 'text/csv; charset=utf-8');
  assert.equal(requests[1][1].body, csv);
  assert.equal(requests[2][1].headers['Content-Type'], 'application/json');
  assert.equal(requests[2][1].body, json);
  assert.deepEqual(JSON.parse(requests[4][1].body), { deviceId: 'fixture-device', hdr: 'on' });
  assert.deepEqual(JSON.parse(requests[5][1].body), { deviceId: 'fixture-device', hdr: 'off' });
  assert.equal(requests[6][0].searchParams.get('deviceId'), 'fixture-device');
});

test('older or unreachable gateways hide recommendations and leave local HDR available', async () => {
  for (const fetch of [
    async () => new Response(null, { status: 404 }),
    async () => { throw new TypeError('Network failure'); },
  ]) {
    const { cinera: bridge } = loadBridge(fetch);
    assert.equal((await bridge.recommendations()).shelves.length, 0);
    assert.equal(await bridge.saveDevicePrefs({ hdr: 'off' }), null);
    assert.equal(await bridge.getDevicePrefs(), null);
    const result = await bridge.importHistory({ provider: 'simkl', content: '[]' });
    assert.equal(typeof result.error, 'string');
  }
});

test('history bridge sets and clears ratings with an explicit null tier', async () => {
  const requests = [];
  const { history } = loadBridge(async (url, options) => {
    assert.equal(url.origin, 'http://fixture.invalid:8097');
    assert.equal(url.pathname, '/api/history/rating');
    assert.equal(url.searchParams.get('api_key'), 'fixture+token&more');
    assert.equal(options.method, 'POST');
    assert.equal(options.headers['Content-Type'], 'application/json');
    requests.push(JSON.parse(options.body));
    return Response.json({ ok: true });
  });

  const item = { tmdbId: 120, mediaType: 'movie', title: 'Fellowship' };
  assert.equal((await history.setRating({ ...item, tier: 'love' })).ok, true);
  assert.equal((await history.setRating({ ...item, tier: null })).ok, true);
  assert.deepEqual(requests, [{ ...item, tier: 'love' }, { ...item, tier: null }]);
});

test('Continue Watching removal uses the authenticated gateway', async () => {
  const payload = { itemId: 'fixture-item', tmdbId: 120, title: 'Fellowship', hash: 'fixture-hash' };
  const requests = [];
  const { cinera } = loadBridge(async (url, options) => {
    requests.push(url.pathname);
    assert.equal(url.origin, 'http://fixture.invalid:8097');
    assert.equal(url.searchParams.get('api_key'), 'fixture+token&more');
    assert.equal(options.method, 'POST');
    assert.deepEqual(JSON.parse(options.body), payload);
    return Response.json({ ok: true });
  });
  assert.equal((await cinera.removeFromContinueWatching(payload)).ok, true);
  assert.deepEqual(requests, ['/api/continue-watching/remove']);
});

test('Continue Watching removal falls back to user data when the gateway lacks the endpoint', async () => {
  const requests = [];
  const { cinera } = loadBridge(async (url, options) => {
    requests.push(url.pathname);
    if (requests.length === 1) return new Response(null, { status: 404 });
    assert.equal(url.origin, 'http://fixture.invalid:8096');
    assert.equal(options.method, 'POST');
    assert.match(options.headers.Authorization, /Token="fixture\+token&more"/);
    assert.deepEqual(JSON.parse(options.body), { PlaybackPositionTicks: 0, Played: false });
    return new Response(null, { status: 204 });
  });
  assert.equal((await cinera.removeFromContinueWatching({ itemId: 'fixture-item' })).ok, true);
  assert.deepEqual(requests, [
    '/api/continue-watching/remove',
    '/Users/fixture-user/Items/fixture-item/UserData',
  ]);
});

test('Continue Watching removal never sends a download ID to the media server', async () => {
  const requests = [];
  const { cinera } = loadBridge(async (url) => {
    requests.push(url.pathname);
    return new Response(null, { status: 404 });
  });
  assert.equal((await cinera.removeFromContinueWatching({ itemId: 'playnow', hash: 'fixture-hash' })).ok, false);
  assert.deepEqual(requests, ['/api/continue-watching/remove']);
});

test('watched and Play Now reports retain media identity and playback session', async () => {
  const requests = [];
  const api = loadBridge(async (url, options) => {
    const parsed = new URL(url);
    assert.equal(parsed.searchParams.get('api_key'), 'fixture+token&more');
    requests.push([parsed.pathname, JSON.parse(options.body)]);
    return Response.json({ ok: true });
  });
  const watched = { tmdbId: 121, mediaType: 'movie', watched: true, itemId: 'fixture-item' };
  const progress = { tmdbId: 15, mediaType: 'tv', sessionId: 'playback', positionSeconds: 85, durationSeconds: 100 };
  const heartbeat = { itemId: 'fixture-item', playSessionId: 'playback', completionOnly: true };
  await api.history.setWatched(watched);
  await api.savePlayNowProgress(progress);
  await api.handoff.heartbeat(heartbeat);
  assert.deepEqual(requests, [
    ['/api/history/watched', watched],
    ['/api/playnow/progress', progress],
    ['/api/handoff/heartbeat', { ...heartbeat, deviceId: 'fixture-device', deviceName: 'Windows PC', platform: 'windows' }],
  ]);
});
