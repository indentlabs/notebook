// Run with: node --test .github/scripts/release_notes.test.js
const test = require('node:test');
const assert = require('node:assert');
const notes = require('./release_notes.js');

const TEMPLATE = `Fixes #

## User-facing changes

<!-- One bullet per thing a user would notice.
     Write "None (internal only)" for refactors. -->

 -

## Implementation notes

 - Did a thing
`;

const withNote = (text) => TEMPLATE.replace(' -\n\n## Impl', `${text}\n\n## Impl`);
const pr = (body, extra = {}) => ({ number: 7, title: 'Add stuff', body, labels: [], user: { login: 'drusepth' }, head: { ref: 'claude/x' }, ...extra });

test('the untouched template counts as missing', () => {
  assert.equal(notes.readNote(TEMPLATE).status, 'missing');
  assert.equal(notes.readNote('No sections at all').status, 'missing');
  assert.equal(notes.readNote(null).status, 'missing');
});

test('"None" in any form is internal', () => {
  assert.equal(notes.readNote(withNote(' - None (internal only)')).status, 'none');
  assert.equal(notes.readNote(withNote(' - None (internal only). README renders now.')).status, 'none');
  assert.equal(notes.readNote(withNote('None')).status, 'none');
  assert.equal(notes.readNote(withNote(' - **None**')).status, 'none');
});

test('reads bullets, continuation lines and bug-fix prefixes', () => {
  const note = notes.readNote(withNote(' - Timelines can have images.\n   - nested detail\n - **Bug fix:** the editor fits on phones.'));
  assert.equal(note.status, 'notes');
  assert.equal(note.notes.length, 2);
  assert.deepEqual(note.notes[0], { text: 'Timelines can have images.', extra: ['  - nested detail'], bugFix: false });
  assert.deepEqual(note.notes[1], { text: 'The editor fits on phones.', extra: [], bugFix: true });
});

test('a section that ends at a --- footer', () => {
  const note = notes.readNote('## User-facing changes\n\n - A change\n\n---\n_Generated_');
  assert.equal(note.notes.length, 1);
});

test('review fails without a note and passes with one', () => {
  const missing = notes.review(pr(TEMPLATE), ['app/models/user.rb']);
  assert.equal(missing.ok, false);
  const ok = notes.review(pr(withNote(' - New button')), ['app/models/user.rb']);
  assert.equal(ok.ok, true);
  assert.deepEqual(ok.add, []);
});

test('review labels internal work', () => {
  assert.deepEqual(notes.review(pr(withNote(' - None')), ['app/a.rb']).add, ['Internal']);
  const bot = notes.review(pr('Bumps rack', { user: { login: 'dependabot[bot]' }, head: { ref: 'dependabot/bundler/rack' } }), ['Gemfile.lock']);
  assert.equal(bot.ok, true);
  assert.deepEqual(bot.add, ['Internal']);
  const docs = notes.review(pr(TEMPLATE), ['docs/a.md', 'test/x_test.rb', '.github/workflows/t.yml']);
  assert.equal(docs.ok, true);
  assert.deepEqual(docs.add, ['Internal']);
});

test('review removes Internal once a real note is written', () => {
  const r = notes.review(pr(withNote(' - New button'), { labels: [{ name: 'Internal' }] }), ['app/a.rb']);
  assert.deepEqual(r.remove, ['Internal']);
});

test('review labels fixes', () => {
  assert.deepEqual(notes.review(pr(withNote(' - Works now'), { title: 'Fix the editor' }), ['app/a.rb']).add, ['Bug']);
  assert.deepEqual(notes.review(pr(withNote(' - **Bug fix:** works now')), ['app/a.rb']).add, ['Bug']);
  assert.deepEqual(notes.review(pr(withNote(' - New\n - Bug fix: old')), ['app/a.rb']).add, []);
});

test('renderNotes groups notes and skips internal PRs', () => {
  const body = notes.renderNotes([
    pr(withNote(' - Timelines have images\n - **Bug fix:** phones'), { number: 1 }),
    pr(withNote(' - Lists load faster'), { number: 2, labels: [{ name: 'Bug' }] }),
    pr(withNote(' - Secret'), { number: 3, labels: [{ name: 'Internal' }] }),
    pr(withNote(' - None (internal only)'), { number: 4 }),
    pr('old style body', { number: 5, title: 'Fix login' }),
  ]);
  assert.equal(body,
    '## ✨ New and improved\n\n- Timelines have images (#1)\n\n' +
    '## 🐛 Bug fixes\n\n- Phones (#1)\n- Lists load faster (#2)\n- Fix login (#5)\n');
});

test('renderNotes with nothing to say', () => {
  assert.match(notes.renderNotes([]), /No user-facing changes/);
});

test('nextVersion bumps the minor version', () => {
  assert.equal(notes.nextVersion('v3.4.0'), 'v3.5.0');
  assert.equal(notes.nextVersion('weird'), 'v1.0.0');
});

test('keptIntro keeps hand-written text above the marker', () => {
  assert.equal(notes.keptIntro(`Big month!\n\n${notes.MARKER}\n\nold`), 'Big month!\n\n');
  assert.match(notes.keptIntro(null), /^<!--/);
});
