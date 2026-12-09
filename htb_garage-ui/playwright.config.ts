import process from 'node:process';
import { defineConfig, devices } from '@playwright/test';

// End-to-end tests of the NUI in a real browser: the game's messages are posted to the page and
// its requests to https://htb_garage/<name> are answered by the tests (e2e/nui.ts).
// Screenshots of each screen go to test-results/screens/ (look at them after UI changes).
const PORT = 5185;

export default defineConfig({
  testDir: './e2e',
  timeout: 30 * 1000,
  expect: { timeout: 5000 },
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 1 : undefined,
  reporter: [['list']],
  use: {
    baseURL: `http://localhost:${PORT}`,
    trace: 'on-first-retry',
    headless: true,
    // A 1080p screen, as most players have (the installed Chrome: no browser download needed)
    viewport: { width: 1920, height: 1080 },
  },
  projects: [{ name: 'chrome', use: { ...devices['Desktop Chrome'], channel: 'chrome', viewport: { width: 1920, height: 1080 } } }],
  webServer: {
    // Called through node: the npm shims mishandle the [htb] folder in the path
    command: `node node_modules/vite/bin/vite.js --port ${PORT} --strictPort`,
    port: PORT,
    reuseExistingServer: !process.env.CI,
  },
});
