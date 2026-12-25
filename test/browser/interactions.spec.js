// Clicks through the screens writers use most, with the tricky test data from
// seed.rb, and checks that what they do actually happens. Every spec also fails
// on any JavaScript error (see support/fixtures.js).
const { test, expect, signedIn, visit, loadSeed } = require('./support/fixtures');

// Mirrors BrowserSeed.tricky in seed.rb.
function tricky(word) {
  return `${word} "Ace" O'Brien \\ C:\\new <b>bold</b> </script><img src=data:x onerror=window.__pageTextRan=1> \${1+1} {{ 2+2 }} &amp;`;
}

const { ids } = loadSeed();

signedIn();

// The category buttons in the page's left-hand navigation (desktop layout).
function categoryButtons(page, label) {
  return page.locator('nav button:visible').filter({ hasText: label });
}

// Clicks each of the two "Secrets" categories (same label, different
// contents) and checks each shows only its own field. Returns the button that
// opens +motive+.
async function expectSameNamedCategoriesSwitch(page, motive, twin) {
  const secrets = categoryButtons(page, `Secrets "Ace" O'Brien`);
  await expect(secrets).toHaveCount(2);
  const shown = (locator) => locator.filter({ visible: true });

  await secrets.nth(0).click();
  await expect(shown(motive).or(shown(twin))).toHaveCount(1);
  const firstIsTwin = (await shown(twin).count()) > 0;
  const [first, second] = firstIsTwin ? [twin, motive] : [motive, twin];

  await secrets.nth(1).click();
  await expect(shown(second)).toHaveCount(1);
  await expect(shown(first)).toHaveCount(0);

  return secrets.nth(firstIsTwin ? 1 : 0);
}

test.describe('page view', () => {
  test('switches between categories, even two with the same name', async ({ page }) => {
    await visit(page, `/plan/characters/${ids.character}`);
    await expectSameNamedCategoriesSwitch(
      page,
      page.getByText(`Revenge "Ace" O'Brien`),
      page.getByText('Twin value'),
    );
  });
});

test.describe('page editor', () => {
  const editorUrl = `/plan/characters/${ids.character}/edit`;
  const textarea = (page, value) => page.locator('textarea[name="field[value]"]').filter({ hasText: value });

  test('switches between categories, even two with the same name', async ({ page }) => {
    await visit(page, editorUrl);
    await expectSameNamedCategoriesSwitch(page, textarea(page, tricky('Revenge')), textarea(page, 'Twin value'));
  });

  test('saves a field when you leave it, and keeps it exactly as typed', async ({ page }) => {
    await visit(page, editorUrl);
    const motiveCategory = await expectSameNamedCategoriesSwitch(page, textarea(page, tricky('Revenge')), textarea(page, 'Twin value'));
    await motiveCategory.click();

    const field = textarea(page, tricky('Revenge')).filter({ visible: true });
    await expect(field).toHaveCount(1);

    const newValue = tricky('Saved');
    const saved = page.waitForResponse((r) => r.request().method() !== 'GET' && new RegExp(`/text_field_update/${ids.field}(\\.json)?$`).test(r.url()));
    await field.fill(newValue);
    await field.blur();
    const response = await saved;
    expect(response.ok(), `saving the field responded with ${response.status()}`).toBeTruthy();

    await visit(page, editorUrl);
    await expect(textarea(page, newValue)).toHaveCount(1);
    await expect(textarea(page, newValue)).toHaveValue(newValue);
    await expect(textarea(page, tricky('Revenge'))).toHaveCount(0);
  });
});

test.describe('page lists', () => {
  test('filters pages as you type in the search box', async ({ page }) => {
    await visit(page, '/plan/characters');

    const search = page.locator('input[x-model="searchQuery"]');
    // Each page's card, found by its View button.
    const card = (id) => page.locator(`a[href$="/plan/characters/${id}"]`).filter({ hasText: 'View', visible: true });
    const expectShown = async (id, shown) => expect(card(id)).toHaveCount(shown ? 1 : 0);

    await expectShown(ids.character, true);
    await expectShown(ids.plain_character, true);

    await search.fill('zephyr');
    await expectShown(ids.character, true);
    await expectShown(ids.plain_character, false);

    // Quotes and backslashes in what you type, and in the names.
    await search.fill(`"ace" o'brien \\`);
    await expectShown(ids.character, true);
    await expectShown(ids.plain_character, false);

    await search.fill('plain');
    await expectShown(ids.plain_character, true);
    await expectShown(ids.character, false);

    await search.fill('');
    await expectShown(ids.character, true);
    await expectShown(ids.plain_character, true);
  });

  // The Tags button sits mid-row on a phone, so a menu hung off it used to run
  // past the right edge of the screen and cut long tag names off.
  for (const [url, tag] of [['/plan/characters', 'Villain'], ['/plan/timelines', 'Epic']]) {
    test(`keeps the tag menu on screen on a phone (${url})`, async ({ page }) => {
      await page.setViewportSize({ width: 375, height: 740 });
      await visit(page, url);

      await page.locator('button:visible').filter({ has: page.locator('i', { hasText: /^label$/ }) }).click();
      const menu = page.locator('[data-dropdown-target="menu"]').filter({ hasText: 'Apply filters' });
      await expect(menu).toBeVisible();

      const width = page.viewportSize().width;
      const box = await menu.boundingBox();
      expect(box.x).toBeGreaterThanOrEqual(0);
      expect(box.x + box.width).toBeLessThanOrEqual(width);

      const label = await menu.getByText(tricky(tag)).boundingBox();
      expect(label.x + label.width).toBeLessThanOrEqual(box.x + box.width);
    });
  }
});

test.describe('timeline editor', () => {
  const editorUrl = `/plan/timelines/${ids.timeline}/edit`;
  const titleInputs = (page) => page.locator('.timeline-event-card:not(.js-template-event-card) input[name*="[title]"]');

  test('shows the events, and opens one in the inspector', async ({ page }) => {
    await visit(page, editorUrl);

    await expect(titleInputs(page)).toHaveCount(2);
    await expect(titleInputs(page).nth(0)).toHaveValue(tricky('Dawn'));
    await expect(titleInputs(page).nth(1)).toHaveValue(tricky('Dusk'));

    // Click the card itself, not one of its inputs.
    await page.locator('.timeline-event-card:not(.js-template-event-card)').nth(1).click({ position: { x: 8, y: 8 } });
    await expect(page.locator('h4[x-text^="selectedEventTitle"]:visible')).toHaveText(tricky('Dusk'));
  });

  test('saves an event title as you type', async ({ page }) => {
    await visit(page, editorUrl);

    const newTitle = tricky('Renamed');
    const saved = page.waitForResponse((r) => r.request().method() !== 'GET' && r.url().includes('timeline_events'));
    await titleInputs(page).nth(0).fill(newTitle);
    const response = await saved;
    expect(response.ok(), `saving the event responded with ${response.status()}`).toBeTruthy();

    await visit(page, editorUrl);
    await expect(titleInputs(page).nth(0)).toHaveValue(newTitle);
  });

  test('links a page by typing @ in an event description', async ({ page }) => {
    await visit(page, editorUrl);

    // The second event has nothing linked yet.
    const event = page.locator(`.timeline-event-container[data-event-id="${ids.timeline_events[1]}"]`);
    const description = event.locator('textarea[name*="[description]"]');
    await description.click();
    await description.evaluate((el) => el.setSelectionRange(el.value.length, el.value.length));
    await description.pressSequentially(' @Zeph');

    const option = event.locator('.linkables-dropdown [x-text="item.name"]').filter({ hasText: 'Zephyr' }).first();
    await expect(option).toBeVisible();

    const linked = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().endsWith('/link'));
    const saved = page.waitForResponse((r) => r.request().method() !== 'GET' && r.url().endsWith(`timeline_events/${ids.timeline_events[1]}`));
    await option.click();
    await expect(description).toHaveValue(new RegExp(`\\[\\[Character-${ids.character}\\]\\] $`));
    const response = await linked;
    expect(response.ok(), `linking the page responded with ${response.status()}`).toBeTruthy();
    await expect(event.locator(`[data-linked-page="Character-${ids.character}"]`)).toHaveCount(1);

    // The mention is saved with the description.
    expect((await saved).ok()).toBeTruthy();
    await visit(page, editorUrl);
    await expect(description).toHaveValue(new RegExp(`\\[\\[Character-${ids.character}\\]\\]`));
  });

  test('adds an event', async ({ page }) => {
    await visit(page, editorUrl);
    const before = await titleInputs(page).count();

    const created = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().includes('timeline_events'));
    await page.getByRole('button', { name: 'Add Event' }).click();
    const response = await created;
    expect(response.ok(), `adding an event responded with ${response.status()}`).toBeTruthy();
    await expect(titleInputs(page)).toHaveCount(before + 1);

    await visit(page, editorUrl);
    await expect(titleInputs(page)).toHaveCount(before + 1);
  });
});

test.describe('document editor: Wordsmith', () => {
  const editorUrl = `/documents/${ids.wordsmith_document}/edit`;
  const editor = (page) => page.locator('#editor');
  // The panel is on the page twice (desktop sidebar and phone sheet).
  const panel = (page) => page.locator('.js-wordsmith-panel:visible');
  const search = (page) => panel(page).locator('.js-wordsmith-search');
  const savedDocument = (page) =>
    page.waitForResponse((r) => r.request().method() !== 'GET' && new RegExp(`/documents/${ids.wordsmith_document}(\\.json)?$`).test(r.url()));

  // Opens the editor and the panel, the way Ctrl+F does while writing.
  async function openWordsmith(page) {
    await visit(page, editorUrl);
    await editor(page).locator('p').first().click();
    await page.keyboard.press('Control+f');
    await expect(search(page)).toBeFocused();
  }

  async function openCheck(page, name) {
    await openWordsmith(page);
    await panel(page).locator('.js-wordsmith-check').filter({ hasText: name }).click();
  }

  const checkItem = (page, word) => panel(page).locator('.js-wordsmith-check-item').filter({ hasText: word }).first();

  test('finds a word, replaces every use of it, and saves', async ({ page }) => {
    await openWordsmith(page);
    await search(page).fill('old');
    await expect(panel(page)).toContainText('Used 2 times');

    await page.keyboard.press('Control+h');
    await expect(panel(page).locator('.js-wordsmith-replace')).toBeFocused();
    await page.keyboard.type('ancient');
    const saved = savedDocument(page);
    await panel(page).getByRole('button', { name: 'Replace all' }).click();
    await expect(editor(page)).toContainText('the ancient door');
    await expect(editor(page)).not.toContainText('old');
    const response = await saved;
    expect(response.ok(), `saving the document responded with ${response.status()}`).toBeTruthy();

    await visit(page, editorUrl);
    await expect(editor(page)).toContainText('lifted the ancient candle');
  });

  test('swaps a synonym into the sentence', async ({ page }) => {
    await openWordsmith(page);
    await search(page).fill('door');
    await page.keyboard.press('Enter');
    await panel(page).getByRole('button', { name: 'Swap “doorway” into your sentence' }).click();
    await expect(editor(page)).toContainText('doorway. Mara');
  });

  test('lists repeated words and steps through one', async ({ page }) => {
    await openCheck(page, 'Repeated words');
    await checkItem(page, 'candle').click();
    // It starts from the use nearest the cursor.
    const position = panel(page).getByText(/^\d of 5$/).filter({ visible: true });
    await expect(position).toBeVisible();
    const before = await position.innerText();
    await panel(page).getByRole('button', { name: 'Next', exact: true }).click();
    await expect(position).not.toHaveText(before);
  });

  test('keeps a personal list of words to watch for', async ({ page }) => {
    await openCheck(page, 'Words to watch');
    await expect(checkItem(page, 'really')).toBeVisible();

    const added = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().includes('/wordsmith/watch_words'));
    await panel(page).locator('.js-wordsmith-watch-input').filter({ visible: true }).fill('swung');
    await page.keyboard.press('Enter');
    expect((await added).ok()).toBeTruthy();
    await expect(checkItem(page, 'swung')).toBeVisible();

    await openCheck(page, 'Words to watch');
    const removed = page.waitForResponse((r) => r.request().method() === 'DELETE' && r.url().includes('/wordsmith/watch_words'));
    await panel(page).getByRole('button', { name: 'Stop watching for “swung”' }).click();
    expect((await removed).ok()).toBeTruthy();
    await expect(panel(page).locator('.js-wordsmith-check-item').filter({ hasText: 'swung' })).toHaveCount(0);
  });

  test('finds a page mentioned in the text and links it', async ({ page }) => {
    await openCheck(page, 'Mentions');
    await expect(checkItem(page, 'Plain Bob')).toBeVisible();

    const linked = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().includes('link_entity'));
    const link = panel(page).getByRole('button', { name: 'Link “Plain Bob” to this document' });
    await link.click();
    expect((await linked).ok()).toBeTruthy();
    await expect(link).toHaveCount(0);
  });

  test('finds the other forms of a word', async ({ page }) => {
    await openWordsmith(page);
    await search(page).fill('lift');
    await expect(panel(page)).toContainText('Not in this document');
    await page.keyboard.press('Enter');
    await panel(page).locator('.js-wordsmith-forms').click();
    await expect(panel(page)).toContainText('Used once');
    await panel(page).getByRole('button', { name: 'Next match' }).click();
    await expect(panel(page)).toContainText('1 of 1');
  });

  test('shows which lines of a poem rhyme', async ({ page }) => {
    await openCheck(page, 'Verse');
    const lines = panel(page).locator('.js-wordsmith-verse-line');
    await expect(lines).toHaveCount(4);
    const letter = (n) => lines.nth(n).locator('.wordsmith-rhyme-letter');
    await expect(letter(2)).toHaveText(/^[A-Z]$/);
    await expect(letter(3)).toHaveText(await letter(2).innerText());
    await expect(letter(0)).not.toHaveText(await letter(2).innerText());
  });

  test('suggests names that sound like one of the writer\'s names', async ({ page }) => {
    await openWordsmith(page);
    await search(page).fill('Mara');
    await page.keyboard.press('Enter');
    await expect(panel(page).locator('.js-wordsmith-names')).toContainText('Tamara');
  });
});

// Signs in as the site admin, not the writer.
test.describe('admin promo codes', () => {
  test.use({ storageState: { cookies: [], origins: [] } });

  test('creates a code for the chosen page types', async ({ page, seed }) => {
    await page.goto('/users/sign_in');
    await page.locator('input[name="user[email]"]').fill(seed.admin_email);
    await page.locator('input[name="user[password]"]').fill(seed.password);
    await page.locator('form#new_user [type="submit"], form[action*="sign_in"] [type="submit"]').first().click();
    await expect(page).not.toHaveURL(/sign_in/);

    await visit(page, '/admin/promos');
    const checked = page.locator('input[name="page_unlock_promo_code[page_types][]"]:checked');
    await expect(checked).not.toHaveCount(0);
    await page.getByRole('button', { name: 'Clear', exact: true }).click();
    await expect(checked).toHaveCount(0);
    await page.getByRole('checkbox', { name: 'Creature' }).check();
    await page.getByLabel('Code', { exact: true }).fill('BROWSER-TEST');
    await page.getByRole('button', { name: 'Create code' }).click();

    const row = page.getByRole('row').filter({ hasText: 'BROWSER-TEST' });
    await expect(row).toContainText('Creature');
    await expect(row).not.toContainText('Flora');
  });
});
