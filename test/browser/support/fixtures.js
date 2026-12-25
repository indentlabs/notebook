// Shared setup for the browser specs.
//
// Every page a spec opens is watched for JavaScript errors: uncaught
// exceptions, console.error calls and Alpine expression errors (Alpine reports
// those with console.warn). A spec fails if any were seen, even if everything
// it clicked worked.
const fs = require('fs');
const path = require('path');
const base = require('@playwright/test');

const ROOT = path.resolve(__dirname, '..', '..', '..');
const SEED_PATH = path.join(ROOT, 'tmp', 'browser_seed.json');
const SIGNED_IN_STATE = path.join(ROOT, 'tmp', 'browser-test-results', 'signed-in.json');

function loadSeed() {
  if (!fs.existsSync(SEED_PATH)) {
    throw new Error(`${SEED_PATH} is missing. Run the tests with bin/browser_tests, which builds it.`);
  }
  return JSON.parse(fs.readFileSync(SEED_PATH, 'utf8'));
}

// Hosts the tests never contact: analytics.
const BLOCKED_HOSTS = /(^|\.)(googletagmanager\.com|google-analytics\.com)$/;

// With LOCAL_ALPINE=1, Alpine is served from the npm packages in
// test/browser/node_modules instead of cdn.jsdelivr.net/unpkg.com, for machines
// that can't reach those CDNs. CI loads the real CDN, like production does.
const LOCAL_SCRIPTS = [
  [/\/@alpinejs\/collapse@[^/]+\/dist\/cdn(\.min)?\.js/, '@alpinejs/collapse/dist/cdn.min.js'],
  [/\/alpinejs@[^/]+\/dist\/cdn(\.min)?\.js/, 'alpinejs/dist/cdn.min.js'],
];

async function routeExternalRequests(context, baseURL) {
  const appOrigin = new URL(baseURL).origin;
  await context.route(
    (url) => url.origin !== appOrigin,
    async (route) => {
      const url = new URL(route.request().url());
      if (BLOCKED_HOSTS.test(url.hostname)) return route.abort();

      if (process.env.LOCAL_ALPINE) {
        for (const [pattern, file] of LOCAL_SCRIPTS) {
          if (pattern.test(url.pathname)) {
            return route.fulfill({
              path: path.join(__dirname, '..', 'node_modules', file),
              contentType: 'application/javascript',
            });
          }
        }
        // Other CDNs (fonts, stylesheets) may be unreachable here too: skip them.
        return route.abort();
      }
      return route.continue();
    },
  );
}

function watchForErrors(page, errors, appOrigin) {
  page.on('pageerror', (error) => {
    errors.push(`Uncaught ${error.message} (on ${page.url()})`);
  });
  page.on('console', (message) => {
    const text = message.text();
    const isAlpineError = /Alpine Expression Error|Alpine Warning/.test(text);
    if (message.type() !== 'error' && !isAlpineError) return;

    // A third-party file (fonts, a CDN stylesheet) that didn't load isn't a bug
    // in the app, and blocked analytics show up here too.
    const source = message.location().url || '';
    if (/^Failed to load resource/.test(text) && source && !source.startsWith(appOrigin)) return;

    errors.push(`console.${message.type()}: ${text}${source ? ` (from ${source})` : ''} (on ${page.url()})`);
  });
}

const test = base.test.extend({
  seed: async ({}, use) => {
    await use(loadSeed());
  },

  // Runs for every spec, whether or not it asks for it.
  pageErrors: [
    async ({ context, page, baseURL }, use) => {
      const errors = [];
      const appOrigin = new URL(baseURL).origin;
      await routeExternalRequests(context, baseURL);
      watchForErrors(page, errors, appOrigin);
      context.on('page', (popup) => watchForErrors(popup, errors, appOrigin));

      await use(errors);

      // Text from the test data that ran as script instead of showing as text.
      const ran = await page.evaluate(() => window.__pageTextRan).catch(() => undefined);
      if (ran) errors.push(`Page text ran as script on ${page.url()}`);

      base.expect(errors, 'JavaScript errors on the page').toEqual([]);
    },
    { auto: true },
  ],
});

// Specs that need a signed-in writer call this at the top of the file.
function signedIn() {
  test.use({ storageState: SIGNED_IN_STATE });
}

// Waits for the page to settle: Alpine initialized and network quiet.
async function visit(page, url) {
  const response = await page.goto(url);
  await page.waitForLoadState('networkidle').catch(() => {});
  return response;
}

module.exports = { test, expect: base.expect, signedIn, visit, loadSeed, SIGNED_IN_STATE, routeExternalRequests };
