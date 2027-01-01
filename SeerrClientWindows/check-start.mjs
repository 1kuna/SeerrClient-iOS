// After vite build, run the signed-out entry from the bundle about to ship.
import { JSDOM } from 'jsdom';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { checkLibraryRenderer, installLibraryFixture } from './test/libraryRenderer.mjs';

const dom = new JSDOM(readFileSync('dist/index.html', 'utf8'), { url: 'https://example.invalid/' });
const { window } = dom;
const { document } = window;
const errors = [];
window.reportError = globalThis.reportError = error => errors.push(String(error));
window.addEventListener('error', event => { errors.push(event.message); event.preventDefault(); });
window.fetch = globalThis.fetch = () => { throw new Error('Unexpected request during startup'); };
Object.assign(globalThis, { window, document, self: window });
for (const field of ['location', 'MutationObserver', 'localStorage', 'HTMLElement']) {
  globalThis[field] = window[field];
}
const library = process.argv.includes('--library') ? installLibraryFixture(window) : null;
if (!library) window.kunaAPI = { state: { get: async () => ({}) } };
// An inconclusive run needs inspection, not a claim about the product.
const watchdog = setTimeout(() => {
  console.log(JSON.stringify({ outcome: 'inconclusive', reason: 'startup timed out' }));
  process.exit(2);
}, library ? 8000 : 3000);
try {
  const entry = document.querySelector('script[type=module][src]').getAttribute('src');
  await import(pathToFileURL('dist/' + entry));
  if (library) {
    await checkLibraryRenderer(window, library);
    const outcome = errors.length ? 'renderer-error' : 'library-actions';
    console.log(JSON.stringify({ entry, outcome, errors }));
    process.exitCode = errors.length ? 1 : 0;
  } else {
    const ready = () => Boolean(document.querySelector('#root form input[type=password]') &&
      document.querySelector('#root form button[type=submit]'));
    const deadline = Date.now() + 2000;
    while (!ready() && !errors.length && Date.now() < deadline) await delay(20);
    if (ready()) await delay(100);
    const outcome = errors.length ? 'renderer-error' : ready() ? 'sign-in' : 'inconclusive';
    console.log(JSON.stringify({ entry, outcome, errors }));
    process.exitCode = outcome === 'sign-in' ? 0 : outcome === 'renderer-error' ? 1 : 2;
  }
} catch (error) {
  console.log(JSON.stringify({ outcome: 'inconclusive', reason: error.message }));
  process.exitCode = 2;
} finally {
  clearTimeout(watchdog);
  window.close();
  if (library) process.exit(process.exitCode ?? 2);
}
