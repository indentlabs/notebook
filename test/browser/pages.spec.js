// Opens the main pages, signed out and as a writer whose names, labels and tags
// are full of quotes, backslashes and markup (see seed.rb), and fails on any
// JavaScript error. Add a page here when you add a screen with its own scripts.
const { test, expect, signedIn, visit, loadSeed } = require('./support/fixtures');

const { ids, username } = loadSeed();

const SIGNED_OUT_PAGES = [
  '/',
  '/users/sign_in',
  '/users/sign_up',
  `/plan/universes/${ids.universe}`,
  `/plan/characters/${ids.character}`,
  `/plan/locations/${ids.location}`,
  `/plan/items/${ids.item}`,
  `/plan/timelines/${ids.timeline}`,
  `/documents/${ids.document}`,
  `/books/${ids.book}`,
  `/@${username}`,
];

const SIGNED_IN_PAGES = [
  '/my/dashboard',
  '/plan/universes',
  `/plan/universes/${ids.universe}`,
  `/plan/universes/${ids.universe}/edit`,
  '/plan/characters',
  '/plan/characters/tagged/villain',
  `/plan/characters/${ids.character}`,
  `/plan/characters/${ids.character}/edit`,
  `/plan/characters/${ids.character}/references`,
  `/plan/characters/${ids.character}/changelog`,
  '/plan/character/attributes',
  '/plan/locations',
  `/plan/locations/${ids.location}`,
  `/plan/locations/${ids.location}/edit`,
  '/plan/items',
  `/plan/items/${ids.item}`,
  `/plan/items/${ids.item}/edit`,
  `/plan/items/${ids.item}/changelog`,
  '/plan/timelines',
  `/plan/timelines/${ids.timeline}`,
  `/plan/timelines/${ids.timeline}/edit`,
  '/documents',
  `/documents/${ids.document}`,
  `/documents/${ids.document}/edit`,
  '/books',
  `/books/${ids.book}`,
  `/books/${ids.book}/edit`,
  '/my/writing-goals',
  '/my/data/tags',
  '/my/referrals',
  `/@${username}`,
];

async function expectPageLoads(page, url) {
  const response = await visit(page, url);
  expect(response.status(), `${url} responded with ${response.status()}`).toBeLessThan(400);
}

test.describe('signed out', () => {
  for (const url of SIGNED_OUT_PAGES) {
    test(`loads ${url}`, async ({ page }) => {
      await expectPageLoads(page, url);
    });
  }
});

test.describe('signed in', () => {
  signedIn();
  for (const url of SIGNED_IN_PAGES) {
    test(`loads ${url}`, async ({ page }) => {
      await expectPageLoads(page, url);
    });
  }
});
