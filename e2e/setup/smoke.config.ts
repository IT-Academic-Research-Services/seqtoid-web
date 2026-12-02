// SeqtoID smoke set: the release lane's browser check (rc-battery.yml browser_e2e, against dev
// pinned to the release candidate; also dispatchable by hand via e2e-automation.yml).
//
// It runs ONLY tests/smoke/, which needs nothing beyond a logged-in user: no samples, no pipeline
// results, no workers. That keeps it valid on any SeqtoID environment (dev, a fresh preview sandbox,
// staging) and fast. The full staging suite (staging.config.ts / gauntlet.config.ts) depends on
// CZI-era fixtures that SeqtoID environments do not have, so its tests failed and retried 4x and a
// run took hours. Here: one retry, short timeouts, a single project.
//
// The project name keeps the "smoke test: " prefix so e2e-automation.yml's
// `--project="smoke test: *"` selects it unchanged.
import { devices, PlaywrightTestConfig } from "@playwright/test";

// The target URL, injected by the caller (e2e-automation.yml base-url -> GAUNTLET_BASE_URL). Fail
// loud rather than guess an environment.
const baseURL = process.env.GAUNTLET_BASE_URL;
if (!baseURL) {
  throw new Error(
    "smoke.config.ts: GAUNTLET_BASE_URL is required (the target environment URL). " +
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
      name: "smoke test: seqtoid",
      testMatch: ["tests/smoke/*.spec.ts"],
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
    storageState: "/tmp/state-smoke.json",
    trace: "retain-on-failure",
    viewport: { width: 1600, height: 900 },
    headless: true,
  },
  workers: 4,
};

export default config;
