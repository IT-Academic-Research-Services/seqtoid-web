import { HREF, MY_DATA, tag } from "@e2e/constants/common";
import { expect, Page, test } from "@e2e/fixtures/test";
import { acceptCookies } from "@e2e/utils/page";

/*
 * Preview smoke: the per-PR sandbox tier of e2e-pr-gate.yml (setup/preview.config.ts).
 *
 * A preview sandbox is a FRESH environment: its own empty DB schema with seeded users only, no
 * samples, no pipeline results, and no Shoryuken workers. So every check here is read-only and
 * needs nothing to exist beyond the logged-in service user. Login itself is covered by
 * globalSetup (Auth0 Universal Login -> /my_data); every authenticated test below reuses that
 * session through storageState.
 *
 * Do NOT add specs here that need pre-existing samples, uploads, or pipeline runs -- those belong
 * to the full staging suite (setup/staging.config.ts), which runs against a seeded environment.
 */

// Fail a page check on any 5xx from the app's own origin while the page loads: a page can render
// its shell and still have every data call behind it broken.
function trackServerErrors(page: Page): string[] {
  const errors: string[] = [];
  const origin = new URL(process.env.BASEURL as string).origin;
  page.on("response", response => {
    const url = response.url();
    if (response.status() >= 500 && url.startsWith(origin)) {
      errors.push(`${response.status()} ${url}`);
    }
  });
  return errors;
}

test.describe("Preview smoke: pages", () => {
  test("home page renders for a signed-out visitor", async ({ browser }) => {
    const context = await browser.newContext({
      storageState: { cookies: [], origins: [] },
    });
    const page = await context.newPage();
    const response = await page.goto(process.env.BASEURL as string);
    expect(response?.status()).toBeLessThan(400);
    await expect(page.getByText(tag)).toBeVisible();
    await expect(page.getByTestId("home-top-nav-login")).toBeVisible();
    await context.close();
  });

  test("my_data loads for the signed-in user", async ({ page }) => {
    const errors = trackServerErrors(page);
    await page.goto(HREF.MYDATA);
    await acceptCookies(page);
    // Still signed in (no bounce to Auth0) and the page shell rendered.
    await expect(page).toHaveURL(/\/my_data/);
    await expect(page.getByText(MY_DATA).first()).toBeVisible();
    await page.waitForLoadState("networkidle");
    expect(errors).toEqual([]);
  });

  test("upload page renders project picker and analysis types", async ({
    page,
  }) => {
    const errors = trackServerErrors(page);
    await page.goto(HREF.UPLOAD);
    await acceptCookies(page);
    await expect(page).toHaveURL(/\/samples\/upload/);
    await expect(page.getByTestId("select-project")).toBeVisible();
    await expect(page.getByTestId("create-project")).toBeVisible();
    await expect(page.getByTestId("analysis-type-mngs")).toBeVisible();
    await page.waitForLoadState("networkidle");
    expect(errors).toEqual([]);
  });
});

test.describe("Preview smoke: read-only API", () => {
  test("GET /projects.json (my_data domain) answers for the signed-in user", async ({
    page,
  }) => {
    const response = await page.request.get(
      "/projects.json?domain=my_data&basic=true",
    );
    expect(response.status()).toBe(200);
    const body = await response.json();
    expect(Array.isArray(body.projects)).toBe(true);
  });

  test("GET /choose_project answers with the user's writable projects", async ({
    page,
  }) => {
    const response = await page.request.get("/choose_project");
    expect(response.status()).toBe(200);
    expect(Array.isArray(await response.json())).toBe(true);
  });

  test("GET /host_genomes/index_public answers without a session", async ({
    browser,
  }) => {
    // A fresh context goes through the fixture's browser wrapper, so it carries the dev WAF CI
    // header exactly like the signed-in tests do -- only the session is dropped.
    const context = await browser.newContext({
      storageState: { cookies: [], origins: [] },
    });
    const response = await context.request.get(
      `${process.env.BASEURL}/host_genomes/index_public`,
    );
    expect(response.status()).toBe(200);
    expect(Array.isArray(await response.json())).toBe(true);
    await context.close();
  });
});
