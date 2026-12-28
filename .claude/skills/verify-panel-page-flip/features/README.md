# Panel Page Flip verification map

The maintained source for proving the user-facing behavior of Panel Page Flip.
Read this index before driving the app, then use the matching feature file as
the recipe. Keep it true to the app: a recipe that no longer matches the UI is
either map drift (fix the map) or a product regression (report it).

## Baseline preconditions

- Launch with `scripts/up.sh` from the repository root and require `Ready.`.
- Run `scripts/doctor.sh` and require every check to PASS. It confirms the
  stack belongs to this checkout and that the nginx image is not older than
  the frontend source.
- Drive only this checkout's stack, through `scripts/drive.sh`.
- Fixture accounts: a plain user and an admin, both verified, read from
  `var/verify/accounts.env` as `PPF_USER_*` and `PPF_ADMIN_*`.
- Fixtures in `/fixtures` inside the driver container: `Navigator Test CBZ.cbz`
  and `Navigator Test PDF.pdf` (three pages, each showing `PAGE <n>`) and
  `Navigator Tagged 007 (1997).cbz` (with ComicInfo.xml).
- A fresh database enables only CBZ uploads.

## Driving conventions

- Start every recipe signed out, in a new browser context.
- Prefer ids, ARIA roles and accessible names over CSS classes or position.
- After signing in, click "Got it" on the cookie banner if it is shown.
- Tag everything a run creates with a run id in its title, and assert only on
  tagged items: comics and reader preferences persist across runs.
- Reset reader preferences (`DELETE /api/reader/preferences`, with the
  `X-XSRF-TOKEN` header from the `XSRF-TOKEN` cookie) before any reader recipe.
- Each sign-in spends one login-limiter attempt (5 per 15 minutes per account);
  re-run `up.sh` to clear it between batches of drivers.

## Proof and skip reporting

- Capture the action and the resulting state: screenshots before and after,
  and the PASS/FAIL line that checked it, all in the run's evidence directory.
- Prove every mutation with a second, independent read: a reload, or a `GET`
  to the app's API from the signed-in page.
- Report the feature file and entry point you drove alongside the evidence path.
- An entry point you could not reach is reported with the attempted step and
  the unmet precondition. Never report it as verified through a different path.

## Feature entry contract

Each feature file starts with an H1 and a paragraph describing the
user-visible behavior, then exactly four H2 sections, in order:
`Sub-features`, `How to get to it (user POV)`,
`Driving it with Playwright (drive.sh)`, and `Gotchas`. The driving section
starts with `Preconditions:` and pairs each user action with its handle and
the observable result.

## Features

- [Sign-in and session](./sign-in.md): route guard, password sign-in, wrong
  password, session persistence, logout. Driver: `scripts/sign-in.mjs`.
- [Upload a comic](./upload.md): single upload from `/upload`, format gating,
  bulk queue at `/upload/bulk`. Drivers: `drive.mjs`, `bulk-upload.mjs`.
- [Library](./library.md): the dashboard listing, search, sort, grid/table
  views. Driver: `drive.mjs` (listing only).
- [Reader](./reader.md): page rendering, navigation, settings, persistence,
  page delivery, touch. Drivers: `drive.mjs`, `mobile-reader.mjs`,
  `reader-mat-and-spread.mjs`, `reader-zoom-regressions.mjs`.
- [Admin comic formats](./admin-formats.md): enabling an upload format and the
  non-admin block. Driver: `drive.mjs`.

## Not yet mapped

Sharing (`/sharing`, `/share/invitation/:token`), folders, tags, user settings
and account deletion, Dropbox sync, password reset and email verification (use
Mailpit), Google sign-in, content reports, and the other admin tabs.
`app:load-demo-fixtures` (`docs/demo-fixtures.md`) seeds multi-user sharing
state for the sharing recipes when they are written.
