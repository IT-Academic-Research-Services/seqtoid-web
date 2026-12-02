// Playwright config for the per-PR preview sandbox smoke tier (e2e-pr-gate.yml).
//
// A preview sandbox is a fresh environment: seeded users, no samples, no pipeline results, no
// Shoryuken. The full staging suite (staging.config.ts / gauntlet.config.ts) needs CZI-era fixtures
// that do not exist there, so every one of its tests failed and retried 4x and a run took hours.
// This config runs ONLY tests/preview/, which needs nothing beyond a logged-in user, and is tuned to
// finish in minutes: one retry, short timeouts, a single project.
//
// The project name keeps the "smoke test: " prefix so e2e-automation.yml's
// `--project="smoke test: *"` selects it unchanged.
import { devices, PlaywrightTestConfig } from "@playwright/test";

// The sandbox URL, injected by the caller (e2e-automation.yml base-url -> GAUNTLET_BASE_URL). Fail
// loud rather than fall back to a shared environment.
const baseURL = process.env.GAUNTLET_BASE_URL;
if (!baseURL) {
  throw new Error(
    "preview.config.ts: GAUNTLET_BASE_URL is required (the preview sandbox URL). " +
      "It is injected via e2e-automation.yml's base-url input.",
  );
}

const config: PlaywrightTestConfig = {
  expect: {
    timeout: 15_000,
  },
  fullyParallel: true,
  globalSetup: require.resolve("@e2e/setup/globalSetup"),
  outputDir: "../playwright-report",
  projects: [
    {
      name: "smoke test: preview sandbox",
      testMatch: ["tests/preview/*.spec.ts"],
      use: {
        ...devices["Desktop Chrome"],
        video: "retain-on-failure",
      },
    },
  ],
  reporter: [["list"], process.env.CI ? ["github"] : ["null"]],
  testDir: "../",
  timeout: 60_000,
  retries: 1,
  use: {
    actionTimeout: 20_000,
    navigationTimeout: 30_000,
    channel: "chromium",
    baseURL,
    ignoreHTTPSErrors: true,
    screenshot: "only-on-failure",
    storageState: "/tmp/state-preview.json",
    trace: "retain-on-failure",
    viewport: { width: 1600, height: 900 },
    headless: true,
  },
  workers: 4,
};

export default config;
