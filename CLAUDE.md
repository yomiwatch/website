# website

## User documentation

The user documentation lives in its own repo, `../docs` (shown on yomi.watch/docs). When a change
makes it wrong or incomplete, update it as part of the same work: a renamed button, menu item or
page, a setting that is added, moved or removed, a changed message in the log or the admin
screen, new or changed behavior a user can notice.

- **Names:** use the exact English labels the UI shows, and follow `../docs/readme.md`
  (structure, anchors, style).
- **Already released** (also text that is wrong today): commit on the oldest docs branch it
  applies to (now `0.x`), then merge that branch upwards into `main`.
- **Not released yet** (still under `[Unreleased]`): commit on `main` of the docs only; it goes
  live with the release.
- Not needed for internal changes (tests, refactoring, CI, tooling, developer docs).
