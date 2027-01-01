import assert from 'node:assert/strict';
import { setTimeout as delay } from 'node:timers/promises';

export function installLibraryFixture(window) {
  const series = { Id: 'series', Type: 'Series', Name: 'Fixture Series', ProviderIds: { Tmdb: '15' } };
  const movie = { Id: 'movie', Type: 'Movie', Name: 'Fixture Movie', ProviderIds: { Tmdb: '121' } };
  const episode = { Id: 'episode', Type: 'Episode', Name: 'Fixture Pilot', SeriesId: 'series', SeriesName: series.Name };
  const fixture = { deletions: [], watched: [], seerrDeletes: [], refreshes: 0, downloadRefreshes: 0 };
  window.kunaAPI = {
    state: { get: async () => ({
      jellyfinUserId: 'fixture', jellyfinToken: 'fixture', seerrCookie: 'fixture', activeJellyfinURL: 'https://jellyfin.invalid',
    }) },
    jellyfin: async ({ path }) => {
      fixture.refreshes += 1;
      if (path.includes('/Resume?')) return { Items: [episode] };
      if (path.includes('IncludeItemTypes=Series')) return { Items: [series] };
      if (path.includes('IncludeItemTypes=Movie')) return { Items: [movie] };
      return { Items: [] };
    },
    resolvePlayback: async () => ({}),
    seerr: async ({ path, method }) => {
      if (path === '/api/v1/discover/watchlist?page=1') {
        return { results: [{ tmdbId: 121, mediaType: 'movie', title: movie.Name }] };
      }
      if (path === '/api/v1/movie/121') return { id: 121, title: movie.Name, mediaType: 'movie' };
      if (path === '/api/v1/movie/121/recommendations') {
        return { results: [{ id: 122, title: 'Fixture Sequel', mediaType: 'movie', releaseDate: '2026-05-01' }] };
      }
      if (path === '/api/v1/movie/121/similar') {
        return { results: [{ id: 121, title: movie.Name, mediaType: 'movie' }, { id: 123, title: 'Fixture Companion', mediaType: 'movie', releaseDate: '2025-03-01' }] };
      }
      if (path === '/api/v1/movie/122') return { id: 122, title: 'Fixture Sequel', mediaType: 'movie' };
      if (method === 'DELETE') {
        fixture.seerrDeletes.push(path);
        throw new Error('Seerr HTTP 404: no watchlist entry');
      }
      if (path.startsWith('/api/v1/discover/trending')) {
        return {
          results: Array.from({ length: 12 }, (_, idx) => ({
            id: 500 + idx,
            mediaType: 'movie',
            title: `Trending Fixture ${idx + 1}`,
            releaseDate: '2026-01-01',
          })),
        };
      }
      if (path.startsWith('/api/v1/service/')) return [];
      return { results: [] };
    },
    qbitTorrents: async () => [],
    playNowStatus: async () => {
      fixture.downloadRefreshes += 1;
      return { items: [] };
    },
    handoff: { current: async () => ({ active: null }) },
    history: {
      get: async () => ({ watchedTmdbIds: [], ratings: {}, ratingsByTmdbId: {} }),
      setWatched: (payload) => new Promise((resolve) => fixture.watched.push({ payload, resolve })),
    },
    deleteFromLibrary: (payload) => new Promise((resolve, reject) => fixture.deletions.push({ payload, resolve, reject })),
  };
  return fixture;
}

export async function checkLibraryRenderer(window, fixture) {
  const { document } = window;
  const find = (selector, label) => [...document.querySelectorAll(selector)].find((node) => node.textContent.trim() === label);
  const wait = async (condition, description) => {
    const deadline = Date.now() + 1500;
    while (!condition() && Date.now() < deadline) await delay(10);
    assert.ok(condition(), description);
  };
  const click = async (selector, label) => {
    await wait(() => find(selector, label), `Missing ${label}`);
    find(selector, label).click();
  };
  const menuFor = async (selector, label) => {
    await wait(() => find(selector, label), `Missing card ${label}`);
    find(selector, label).dispatchEvent(new window.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    await wait(() => document.querySelector('[role=menu]'), 'Library context menu did not open');
    assert.ok(find('[role=menuitem]', 'View Details & Rate'));
    assert.equal(find('[role=menuitem]', 'Not for me'), undefined);
  };
  const seriesCard = () => find('.poster-card .poster-title', 'Fixture Series');
  const resumeCard = () => find('.cw-card .poster-sub', 'Fixture Pilot');
  const reload = async () => {
    const before = fixture.refreshes;
    window.dispatchEvent(new window.Event('focus'));
    await wait(() => fixture.refreshes >= before + 3, 'Focus did not refresh the library');
    await delay(25);
  };

  await wait(() => find('.section-title', 'Trending Now'), 'Discover Trending shelf did not render');
  const trendingRow = document.querySelector('.poster-row');
  assert.ok(trendingRow, 'Missing Discover poster row');
  let scrollLeftValue = 0;
  Object.defineProperty(trendingRow, 'clientWidth', { configurable: true, get: () => 600 });
  Object.defineProperty(trendingRow, 'scrollWidth', { configurable: true, get: () => 2000 });
  Object.defineProperty(trendingRow, 'scrollLeft', {
    configurable: true,
    get: () => scrollLeftValue,
    set: (v) => { scrollLeftValue = Math.max(0, Math.min(1400, Number(v) || 0)); },
  });
  trendingRow.scrollBy = ({ left = 0 }) => {
    trendingRow.scrollLeft = scrollLeftValue + left;
    trendingRow.dispatchEvent(new window.Event('scroll'));
  };
  window.dispatchEvent(new window.Event('resize'));
  await wait(() => document.querySelector('button[aria-label="Scroll Trending Now right"]'), 'Right shelf arrow did not appear');
  assert.equal(document.querySelector('button[aria-label="Scroll Trending Now left"]'), null);
  document.querySelector('button[aria-label="Scroll Trending Now right"]').click();
  await wait(() => scrollLeftValue > 0 && document.querySelector('button[aria-label="Scroll Trending Now left"]'), 'Right arrow did not scroll shelf');
  document.querySelector('button[aria-label="Scroll Trending Now left"]').click();
  await wait(() => scrollLeftValue === 0 && !document.querySelector('button[aria-label="Scroll Trending Now left"]'), 'Left arrow did not scroll shelf back to start');

  await click('button.top-tab', 'Library');
  await menuFor('.cw-card .poster-sub', 'Fixture Pilot');
  await click('[role=menuitem]', 'Remove from Library');
  await click('button', 'Remove');
  await wait(() => fixture.deletions.length === 1 && !seriesCard() && !resumeCard(), 'Delete did not hide series and episode immediately');
  assert.equal(find('button', 'Cancel'), undefined);
  assert.doesNotMatch(document.body.textContent, /Removing…/);
  assert.deepEqual(fixture.deletions[0].payload, { tmdbId: 15, mediaType: 'tv', title: 'Fixture Series' });
  await reload();
  assert.equal(seriesCard(), undefined);
  assert.equal(resumeCard(), undefined);

  fixture.deletions[0].reject(new Error('Fixture storage error'));
  await wait(() => seriesCard() && resumeCard() && document.querySelector('[role=alert]'), 'Delete failure did not restore the series and episode');
  assert.match(document.body.textContent, /Couldn’t remove Fixture Series/);
  assert.match(document.querySelector('[role=alert]').textContent, /Fixture storage error/);

  await menuFor('.poster-card .poster-title', 'Fixture Series');
  await click('[role=menuitem]', 'Remove from Library');
  await click('button', 'Remove');
  await wait(() => fixture.deletions.length === 2 && !seriesCard() && !resumeCard(), 'Delete retry did not hide the series');
  const downloadsBefore = fixture.downloadRefreshes;
  fixture.deletions[1].resolve({ ok: true, deleted: { arr: true } });
  await wait(() => fixture.downloadRefreshes > downloadsBefore, 'Delete success did not refresh downloads');
  await reload();
  assert.equal(seriesCard(), undefined);
  assert.equal(resumeCard(), undefined);

  await menuFor('.poster-card .poster-title', 'Fixture Movie');
  await click('[role=menuitem]', 'View Details & Rate');
  await wait(() => document.querySelector('.modal-backdrop')?.textContent.includes('Not for me'), 'Details lost the Not for me rating');
  assert.ok(find('.modal-backdrop button', 'In Watchlist'));
  await click('.modal-backdrop button', 'Mark Watched');
  await wait(() => fixture.watched.length === 1 && find('.modal-backdrop button', 'Watchlist'), 'Mark Watched did not remove its Watchlist bookmark immediately');
  assert.deepEqual(fixture.watched[0].payload, {
    tmdbId: 121, mediaType: 'movie', title: 'Fixture Movie', watched: true, itemId: 'movie',
  });
  fixture.watched[0].resolve({ ok: true });
  await wait(() => fixture.seerrDeletes.length === 1, "Mark Watched didn't delete from the signed-in Seerr watchlist");
  assert.equal(fixture.seerrDeletes[0], '/api/v1/watchlist/121?mediaType=movie');
  assert.ok(find('.modal-backdrop button', 'Watchlist'));
  await wait(() => find('.modal-backdrop .similar-title', 'Similar Movies'), 'Similar Movies section did not render in detail modal');
  assert.ok(find('.modal-backdrop .poster-title', 'Fixture Sequel'));
  assert.ok(find('.modal-backdrop .poster-title', 'Fixture Companion'));
  find('.modal-backdrop .poster-title', 'Fixture Sequel').click();
  await wait(() => document.querySelector('.modal-panel')?.textContent.includes('Fixture Sequel'), 'Clicking a similar movie did not open its details');
}
