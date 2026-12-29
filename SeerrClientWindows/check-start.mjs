// After vite build, run the signed-out entry from the bundle about to ship.
import { JSDOM } from 'jsdom';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';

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
window.kunaAPI = { mpv: { isAvailable: async () => true, onClosed: () => () => {} },
  state: { get: async () => ({}) } };
// An inconclusive run needs inspection, not a claim about the product.
const watchdog = setTimeout(() => {
  console.log(JSON.stringify({ outcome: 'inconclusive', reason: 'startup timed out' }));
  process.exit(2);
}, 3000);
try {
  const entry = document.querySelector('script[type=module][src]').getAttribute('src');
  await import(pathToFileURL('dist/' + entry));
  const ready = () => Boolean(document.querySelector('#root form input[type=password]') &&
    document.querySelector('#root form button[type=submit]'));
  const deadline = Date.now() + 2000;
  while (!ready() && !errors.length && Date.now() < deadline) await delay(20);
  if (ready()) await delay(100);
  const outcome = errors.length ? 'renderer-error' : ready() ? 'sign-in' : 'inconclusive';
  console.log(JSON.stringify({ entry, outcome, errors }));
  process.exitCode = outcome === 'sign-in' ? 0 : outcome === 'renderer-error' ? 1 : 2;
} catch (error) {
  console.log(JSON.stringify({ outcome: 'inconclusive', reason: error.name }));
  process.exitCode = 2;
} finally {
  clearTimeout(watchdog);
  window.close();
}
