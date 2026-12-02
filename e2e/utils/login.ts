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
  await page.waitForURL("**/my_data**");
}
