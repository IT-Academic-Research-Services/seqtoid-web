import { Page } from "@playwright/test";
import { getByName } from "./selectors";

// Auth0 New Universal Login (auth.<env>.seqtoid.org/u/login) names the email
// field "username" and the submit button "action". The old CZI hosted login
// page used "email" / "submit", which no longer exist.
const AUTH0_SUBMIT = 'button[type="submit"][data-action-button-primary="true"]';

export async function login(
  page: Page,
  username?: string,
  password?: string,
): Promise<void> {
  if (!username || !password) {
    throw new Error(
      "e2e login: CZID_USERNAME and CZID_PASSWORD must both be set (one is empty).",
    );
  }
  await page.locator(getByName("username")).fill(username);
  await page.locator(getByName("password")).fill(password);
  await page.locator(AUTH0_SUBMIT).click();
  try {
    // Dev's WAF only exempts CI runners carrying x-seqtoid-ci-key, which fixtures/test.ts adds with
    // a Playwright route on the app origin. Playwright does not route redirect hops, so Auth0's 302
    // back to <app>/auth/auth0/callback goes out WITHOUT the header and the WAF answers 403 before
    // the app sees it (the auth code is still unused). Re-issue that same callback as a direct
    // navigation, which IS routed and carries the header. No-op wherever the callback goes through.
    await page.waitForURL(
      url =>
        url.pathname.startsWith("/my_data") ||
        url.pathname.startsWith("/auth/auth0/callback"),
      { timeout: 60_000 },
    );
    if (new URL(page.url()).pathname.startsWith("/auth/auth0/callback")) {
      await page.goto(page.url());
    }
    await page.waitForURL("**/my_data**", { timeout: 60_000 });
  } catch (err) {
    // Say where login actually landed (Auth0 error, a post-login gate, a slow redirect) instead
    // of a bare timeout. Origin + path only: the callback query carries the auth code and state.
    const landed = new URL(page.url());
    const alerts = await page
      .locator(
        '[role="alert"], [id^="error-element"], .ulp-input-error-message',
      )
      .allInnerTexts()
      .catch(() => []);
    const heading = await page
      .locator("h1")
      .first()
      .innerText({ timeout: 2_000 })
      .catch(() => "");
    throw new Error(
      `e2e login: did not reach /my_data. Landed on ${landed.origin}${landed.pathname}` +
        (heading ? ` (h1: "${heading.trim()}")` : "") +
        (alerts.length ? ` alerts: ${JSON.stringify(alerts)}` : "") +
        `. Cause: ${(err as Error).message.split("\n")[0]}`,
    );
  }
}
