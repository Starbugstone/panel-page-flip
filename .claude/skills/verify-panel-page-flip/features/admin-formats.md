# Admin comic formats

An administrator chooses which comic formats users may upload (CBZ, CBR, CB7,
CBT, PDF) in the admin dashboard. Non-admins cannot read or change the
setting.

## Sub-features

- `admin.formats.list`: the Formats tab lists CBZ, CBR, CB7, CBT and PDF.
- `admin.formats.enable`: enabling a format and saving persists it.
- `admin.formats.forbidden`: a non-admin gets 401/403 from the admin API.

## How to get to it (user POV)

- Header link "Admin dashboard" (`/admin`, admins only), then the "Formats" tab.

## Driving it with Playwright (drive.sh)

Preconditions: baseline state; signed in as the fixture admin.

`scripts/drive.mjs` step 1 covers list and enable; step 5 covers forbidden.

- List: `goto /admin`; click the tab whose name contains "format" → the panel
  text contains CBZ, CBR, CB7, CBT and PDF.
- Enable: click checkbox `#format-pdf` until `aria-checked="true"`, click the
  button "Save enabled formats" → `GET /api/admin/comic-formats` reports
  `"pdf":{…"enabled":true}`.
- Forbidden: signed in as the fixture user, `GET /api/admin/comic-formats`
  from the page → 401 or 403.

## Gotchas

- The format toggles are checkboxes with `id="format-<name>"`, not switches.
- The setting is global and persists across runs: a later run starts with PDF
  already enabled, so assert on the end state, not on the click.
- CBR, CB7 and CBT also need their extraction tools in the php image
  (`docs/comic-formats.md`); enabling them proves the setting, not extraction.
