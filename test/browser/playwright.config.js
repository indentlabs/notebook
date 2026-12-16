// Browser tests: see docs/release_safety.md. Run them with bin/browser_tests,
// which builds the test data first.
const { defineConfig } = require('@playwright/test');

const PORT = process.env.BROWSER_TEST_PORT || '3100';
const baseURL = `http://127.0.0.1:${PORT}`;

module.exports = defineConfig({
  testDir: '.',
  testMatch: '*.spec.js',
  // One Rails server on SQLite: run the specs one at a time.
  workers: 1,
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: 0,
  timeout: 60_000,
  expect: { timeout: 10_000 },
  reporter: process.env.CI ? [['list'], ['github']] : 'list',
  outputDir: '../../tmp/browser-test-results',
  use: {
    baseURL,
    viewport: { width: 1400, height: 1000 },
    screenshot: 'only-on-failure',
    trace: 'off',
    ...(process.env.CHROMIUM_PATH ? { launchOptions: { executablePath: process.env.CHROMIUM_PATH } } : {}),
  },
  projects: [
    { name: 'sign-in', testMatch: 'sign_in.setup.js' },
    { name: 'chromium', dependencies: ['sign-in'] },
  ],
  webServer: {
    command: `bundle exec rails server -p ${PORT} -b 127.0.0.1`,
    cwd: '../..',
    url: `${baseURL}/users/sign_in`,
    timeout: 180_000,
    // bin/browser_tests rebuilds the database, so always start a fresh server.
    reuseExistingServer: false,
    stdout: 'ignore',
    stderr: 'pipe',
    env: {
      RAILS_ENV: 'test',
      // Eager load the app the way production does (config/environments/test.rb).
      CI: 'true',
      // Keeps CSRF protection on, as in production (config/environments/test.rb).
      BROWSER_TESTS: 'true',
      DATABASE_URL: process.env.DATABASE_URL || 'sqlite3:db/browser_test.sqlite3',
      WEB_CONCURRENCY: '0',
      RAILS_MAX_THREADS: '5',
    },
  },
});
