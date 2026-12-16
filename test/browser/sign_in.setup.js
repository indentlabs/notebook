// Signs the test writer in once through the real sign-in form, and saves the
// session for the specs that call signedIn().
const { test, expect, SIGNED_IN_STATE } = require('./support/fixtures');

test('sign in as the test writer', async ({ page, seed }) => {
  await page.goto('/users/sign_in');
  await page.locator('input[name="user[email]"]').fill(seed.email);
  await page.locator('input[name="user[password]"]').fill(seed.password);
  await page.locator('form#new_user [type="submit"], form[action*="sign_in"] [type="submit"]').first().click();
  await expect(page).not.toHaveURL(/sign_in/);
  await page.context().storageState({ path: SIGNED_IN_STATE });
});
