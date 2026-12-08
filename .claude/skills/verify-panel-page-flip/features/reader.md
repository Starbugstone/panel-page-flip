# Reader

Opening a comic at `/read/<id>` shows its pages one at a time (or as a
continuous strip or a two-page spread), with buttons, keyboard and touch
navigation, a settings popover, and progress saved per account.

## Sub-features

- `reader.render`: page images render with `alt="Page <n> of <title>"`.
- `reader.nav`: the "Next" button and ArrowRight advance a page; `#reader-page-input` jumps.
- `reader.settings`: the "Reader settings" popover changes mode, page size and progress bar.
- `reader.persist`: settings and progress survive a reload.
- `reader.delivery`: pages arrive from `/api/comics/<id>/pages/<n>` as WebP.
- `reader.touch`: swipe, tap zones, pinch and double tap on a phone viewport.

## How to get to it (user POV)

- Click a comic's cover or its "Read <title>" link in the library.
- Open `/read/<id>` directly (resumes at the saved page).

## Driving it with Playwright (drive.sh)

Preconditions: signed in as the fixture user; reader preferences reset; a
run-tagged three-page comic uploaded.

`scripts/drive.mjs` step 4 covers render, nav, settings, persist and delivery;
`scripts/mobile-reader.mjs` covers touch on a phone viewport.

- Render: `goto /read/<id>`; fill `#reader-page-input` with `1` and press
  Enter → `img[alt*="Page 1"]` is visible and the screenshot shows `PAGE 1`.
- Nav: click the first button whose name starts with "Next" →
  `img[alt*="Page 2"]`; press ArrowRight → `img[alt*="Page 3"]`.
- Settings: click button "Reader settings"; in the combobox named "Page size"
  choose "Fit width" → `[data-page-fit]` has `data-page-fit="width"`. Toggle
  the switch whose aria-label contains "progress" → the `progressbar` role
  disappears, and returns when toggled back.
- Mode gate: choose "Two pages" in the first combobox → `#reader-cover-alone`
  enables; outside two-page mode it is disabled.
- Persist: reload → `data-page-fit` is still `width`.
- Delivery: the page responses for `/api/comics/<id>/pages/<n>` are 200 with a
  `content-type` containing `webp`.

## Gotchas

- A comic resumes at its saved page. Jump to page 1 before asserting on it.
- Preferences outlive the run; reset them first or the previous run's mode
  breaks page assertions.
- `#reader-cover-alone` and `#reader-context-override` are disabled by design
  outside their modes; prove they re-enable rather than flagging them.
- Gestures, transforms and viewport units can only be judged on a touch
  viewport in a real layout; the unit tests cannot see them.
