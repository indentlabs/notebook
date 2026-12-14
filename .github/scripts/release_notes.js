// Shared logic for the release-notes workflows:
//   .github/workflows/release_notes_check.yml  labels each PR and checks its
//                                              "User-facing changes" note
//   .github/workflows/release_draft.yml        rebuilds the draft GitHub
//                                              release after each merge
// See docs/releases.md for how the pieces fit together.
//
// Pure functions at the top are unit tested by release_notes.test.js
// (run with `node --test .github/scripts/release_notes.test.js`).

const INTERNAL_LABEL = 'Internal';
const BUG_LABEL = 'Bug';

// Everything below this line in the draft release is regenerated on every
// merge. Anything above it (an intro, highlights) is kept.
const MARKER = '<!-- release-notes:generated -->';

// A PR that only touches these paths can't change anything a user sees, so it
// needs no note and is labeled Internal.
const INTERNAL_PATHS = [
  /^\.github\//,
  /^test\//,
  /^spec\//,
  /^docs\//,
  /^script\//,
  /^\.[^/]+$/, // dotfiles at the root: .rubocop.yml, .gitignore, ...
  /\.md$/i,
  /\.rdoc$/i,
];

const BUG_FIX_PREFIX = /^(\*\*|__)?bug ?fix(ed)?:?(\*\*|__)?:?\s*/i;
const NONE_NOTE = /^(\*\*|__)?none\b/i;

// Returns the text of the "User-facing changes" section with HTML comments
// removed, or null if the PR body has no such section.
function userFacingSection(body) {
  if (!body) return null;
  const text = body.replace(/\r\n/g, '\n').replace(/<!--[\s\S]*?-->/g, '');
  const match = text.match(/^#{1,6}\s*user[- ]facing changes\s*$/im);
  if (!match) return null;
  const rest = text.slice(match.index + match[0].length);
  const next = rest.search(/^#{1,6}\s|^---\s*$/m);
  return (next === -1 ? rest : rest.slice(0, next)).trim();
}

// Splits a section into top-level bullets. Each bullet keeps its own
// continuation lines and nested bullets, so multi-line notes survive intact.
function parseBullets(section) {
  if (!section) return [];
  const bullets = [];
  let current = null;
  for (const line of section.split('\n')) {
    const top = line.match(/^ {0,2}[-*+](?:\s+(.*))?$/);
    if (top) {
      current = { lines: [(top[1] || '').trim()] };
      bullets.push(current);
    } else if (current && line.trim() !== '') {
      current.lines.push(line.replace(/^ {0,3}/, '  '));
    } else if (!current && line.trim() !== '') {
      // Plain prose with no bullet: treat the paragraph as one note.
      current = { lines: [line.trim()] };
      bullets.push(current);
    }
  }
  // The template's empty " -" bullet doesn't count as a note.
  return bullets
    .map((b) => ({ text: b.lines[0], extra: b.lines.slice(1) }))
    .filter((b) => b.text !== '');
}

// Classifies a PR's note.
//   { status: 'missing' }  no section, or only the template's empty bullet
//   { status: 'none' }     the author wrote "None" (internal only)
//   { status: 'notes', notes: [{ text, extra, bugFix }] }
function readNote(body) {
  const section = userFacingSection(body);
  if (section === null) return { status: 'missing' };
  const bullets = parseBullets(section);
  if (bullets.length === 0) return { status: 'missing' };
  if (NONE_NOTE.test(bullets[0].text)) return { status: 'none' };
  return {
    status: 'notes',
    notes: bullets.map((b) => ({
      text: b.text.replace(BUG_FIX_PREFIX, '').replace(/^./, (c) => c.toUpperCase()),
      extra: b.extra,
      bugFix: BUG_FIX_PREFIX.test(b.text),
    })),
  };
}

function isDependabot(pr) {
  const login = (pr.user && pr.user.login) || '';
  const branch = (pr.head && pr.head.ref) || '';
  return login === 'dependabot[bot]' || branch.startsWith('dependabot/');
}

function onlyInternalFiles(files) {
  return files.length > 0 && files.every((f) => INTERNAL_PATHS.some((re) => re.test(f)));
}

function looksLikeFix(pr) {
  const branch = (pr.head && pr.head.ref) || '';
  return /^fix(es|ed)?\b/i.test(pr.title || '') || /^(bug)?fix|^hotfix/i.test(branch);
}

// Decides the labels to add and remove, and whether the check passes.
function review(pr, files) {
  const note = readNote(pr.body);
  const add = [];
  const remove = [];
  const has = (name) => (pr.labels || []).some((l) => l.name === name);

  const internal = isDependabot(pr) || note.status === 'none' ||
    (note.status === 'missing' && onlyInternalFiles(files));

  if (internal && !has(INTERNAL_LABEL)) add.push(INTERNAL_LABEL);
  if (!internal && note.status === 'notes' && has(INTERNAL_LABEL)) remove.push(INTERNAL_LABEL);

  const allFixes = note.status === 'notes' && note.notes.every((n) => n.bugFix);
  if (!internal && (looksLikeFix(pr) || allFixes) && !has(BUG_LABEL)) add.push(BUG_LABEL);

  let ok = true;
  let message;
  if (isDependabot(pr)) {
    message = 'Dependabot update: left out of the release notes.';
  } else if (note.status === 'none') {
    message = 'Marked "None (internal only)": left out of the release notes.';
  } else if (note.status === 'notes') {
    message = `${note.notes.length} user-facing note(s) will go in the release notes.`;
  } else if (internal) {
    message = 'Only tests, docs or CI files changed: left out of the release notes.';
  } else {
    ok = false;
    message = 'Fill in "## User-facing changes" in the PR description with one bullet per ' +
      'change a user would notice, or write "None (internal only)". See docs/releases.md.';
  }
  return { ok, message, add, remove, note };
}

// Builds the generated part of the draft release from merged PRs.
function renderNotes(prs) {
  const features = [];
  const fixes = [];
  for (const pr of prs) {
    const labels = (pr.labels || []).map((l) => l.name);
    if (labels.includes(INTERNAL_LABEL) || isDependabot(pr)) continue;
    const note = readNote(pr.body);
    if (note.status === 'none') continue;
    const ref = ` (#${pr.number})`;
    if (note.status === 'missing') {
      // Merged without a note (e.g. before this check existed): fall back to
      // the title so it isn't silently dropped. Edit it on release day.
      (labels.includes(BUG_LABEL) || looksLikeFix(pr) ? fixes : features).push([`${pr.title}${ref}`]);
      continue;
    }
    const prIsFix = (labels.includes(BUG_LABEL) || looksLikeFix(pr)) && note.notes.every((n) => !n.bugFix);
    for (const n of note.notes) {
      (n.bugFix || prIsFix ? fixes : features).push([`${n.text}${ref}`, ...n.extra]);
    }
  }
  const section = (title, items) =>
    items.length ? `## ${title}\n\n${items.map((lines) => `- ${lines.join('\n')}`).join('\n')}\n` : '';
  const body = [section('✨ New and improved', features), section('🐛 Bug fixes', fixes)]
    .filter(Boolean)
    .join('\n');
  return body || '_No user-facing changes merged yet._\n';
}

function nextVersion(tag) {
  const m = (tag || '').match(/^v?(\d+)\.(\d+)\.(\d+)$/);
  if (!m) return 'v1.0.0';
  return `v${m[1]}.${Number(m[2]) + 1}.0`;
}

// Text above the marker in an existing draft, which the author wrote by hand.
function keptIntro(existingBody) {
  if (!existingBody || !existingBody.includes(MARKER)) {
    return '<!-- Write an intro or highlights above the marker below. Everything under it is ' +
      'rebuilt from merged PRs each time something merges to master. -->\n';
  }
  return existingBody.slice(0, existingBody.indexOf(MARKER));
}

// ---------------------------------------------------------------------------
// Entry points for actions/github-script.

async function checkPullRequest({ github, context, core }) {
  const pr = context.payload.pull_request;
  const { owner, repo } = context.repo;
  const files = await github.paginate(github.rest.pulls.listFiles, {
    owner, repo, pull_number: pr.number, per_page: 100,
  });
  const result = review(pr, files.map((f) => f.filename));

  // PRs from forks get a read-only token, so labeling can fail there. The
  // check itself still counts.
  for (const name of result.add) {
    await github.rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: [name] })
      .then(() => core.info(`Added label ${name}`))
      .catch((e) => core.warning(`Couldn't add ${name}: ${e.message}`));
  }
  for (const name of result.remove) {
    await github.rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name })
      .then(() => core.info(`Removed label ${name}`))
      .catch((e) => core.warning(`Couldn't remove ${name}: ${e.message}`));
  }

  if (result.ok) core.info(result.message);
  else core.setFailed(result.message);
}

async function updateDraft({ github, context, core, dryRun = false }) {
  const { owner, repo } = context.repo;

  const releases = await github.paginate(github.rest.repos.listReleases, { owner, repo, per_page: 100 });
  const published = releases
    .filter((r) => !r.draft && r.published_at)
    .sort((a, b) => new Date(b.published_at) - new Date(a.published_at));
  const last = published[0];
  const draft = releases.find((r) => r.draft && (r.body || '').includes(MARKER));

  // Everything merged since the latest published release.
  const from = new Date(last ? last.published_at : 0);

  const prs = [];
  for await (const page of github.paginate.iterator(github.rest.pulls.list, {
    owner, repo, state: 'closed', base: 'master', sort: 'updated', direction: 'desc', per_page: 100,
  })) {
    for (const pr of page.data) {
      if (pr.merged_at && new Date(pr.merged_at) > from) prs.push(pr);
    }
    // Sorted by last update; a PR merged after `from` was updated after it too.
    const oldest = page.data[page.data.length - 1];
    if (!oldest || new Date(oldest.updated_at) < from) break;
  }
  prs.sort((a, b) => new Date(a.merged_at) - new Date(b.merged_at));

  const body = `${keptIntro(draft && draft.body)}${MARKER}\n\n${renderNotes(prs)}`;
  core.info(`${prs.length} PR(s) merged since ${from.toISOString()}`);

  if (dryRun) {
    core.info(body);
    return body;
  }

  if (draft) {
    await github.rest.repos.updateRelease({ owner, repo, release_id: draft.id, body });
    core.info(`Updated draft ${draft.html_url}`);
  } else {
    if (prs.length === 0) return core.info('Nothing merged since the last release; no draft needed.');
    const tag = nextVersion(last && last.tag_name);
    const month = new Date().toLocaleString('en-US', { month: 'long', year: 'numeric', timeZone: 'UTC' });
    const created = await github.rest.repos.createRelease({
      owner, repo, draft: true, tag_name: tag, target_commitish: 'master',
      name: `${tag.slice(1)} - ${month} release`, body,
    });
    core.info(`Created draft ${created.data.html_url}`);
  }
}

module.exports = {
  MARKER, INTERNAL_LABEL, BUG_LABEL,
  userFacingSection, parseBullets, readNote, review, renderNotes, nextVersion, keptIntro,
  checkPullRequest, updateDraft,
};
