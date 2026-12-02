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
    await page.waitForURL("**/my_data**", { timeout: 60_000 });
  } catch (err) {
    // Say where login actually landed (Auth0 error, a post-login gate, a slow redirect) instead
    // of a bare timeout. Never include the credentials.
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
      `e2e login: did not reach /my_data. Landed on ${page.url()}` +
        (heading ? ` (h1: "${heading.trim()}")` : "") +
        (alerts.length ? ` alerts: ${JSON.stringify(alerts)}` : "") +
        `. Cause: ${(err as Error).message.split("\n")[0]}`,
    );
  }
}
