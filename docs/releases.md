# Releases and release notes

Notebook.ai publishes a GitHub release roughly once a month. The release notes
write themselves from pull request descriptions, so release day is: open the
draft, tidy it, press Publish.

## Release day

1. Go to [Releases](https://github.com/indentlabs/notebook/releases). The top
   entry is a **Draft** listing everything merged to master since the last
   published release.
2. Edit it: give it a title, write an intro or highlights **above** the
   `<!-- release-notes:generated -->` marker, and reword or remove notes below
   it if needed.
3. Press **Publish release**. This creates the tag (the draft suggests the next
   minor version, e.g. `v3.5.0`; change it in the tag box if you like).

The next merge to master starts a new draft.

Edits **above** the marker are kept when the draft refreshes. Edits **below**
it are replaced on the next merge, so make those last, right before
publishing. To refresh the draft by hand, run the **Release draft** workflow
from the Actions tab.

## How it works

- **Each PR's "User-facing changes" section** (from
  `.github/PULL_REQUEST_TEMPLATE.md`) becomes its release notes, one bullet
  per note, with the PR number added.
- **The "Release notes" check** (`.github/workflows/release_notes_check.yml`)
  fails a PR into master until that section has a note. Write
  `None (internal only)` for refactors, dependency bumps and infra work. It
  passes on its own for Dependabot PRs and for PRs that only touch tests,
  docs or CI files.
- **Labels are set automatically** by that check:
  - `Internal`: the note says "None", the PR is from Dependabot, or it only
    touches tests/docs/CI. Internal PRs are left out of the release notes.
    Writing a real note later removes the label.
  - `Bug`: the title starts with "Fix", the branch starts with `fix/`,
    `bugfix/` or `hotfix/`, or every note starts with "Bug fix:".
- **The draft** (`.github/workflows/release_draft.yml`) is rebuilt after every
  merge to master, and once a day to pick up labels or descriptions edited
  after merging. Notes are grouped into:
  - **✨ New and improved**: everything else.
  - **🐛 Bug fixes**: notes starting with `**Bug fix:**`, and every note of a
    PR labeled `Bug` (unless some of its notes are marked "Bug fix:", in which
    case only those are).
- A PR merged without a note shows up under its title, so nothing is dropped
  silently.

The logic lives in `.github/scripts/release_notes.js`, tested by
`node --test .github/scripts/release_notes.test.js` (part of the Tests
workflow).

## Writing a good note

The bullets are copied word for word into the public changelog. Write each
one the way a user would read it: a complete sentence in plain language, with
no file, class or route names and no "this PR".

The PR title is the fallback when a PR has no notes (older PRs, or one merged
without the check), so write titles as short changelog lines too: "Timelines
can have cover images", not "Today's changes".

```markdown
## User-facing changes

 - Timelines can now have cover images.
 - **Bug fix:** the timeline editor no longer runs off the side of phone screens.
```
