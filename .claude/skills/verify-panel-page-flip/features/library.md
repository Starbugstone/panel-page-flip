# Library

The signed-in home page, `/dashboard`, lists the comics the user owns or has
accepted, with search, sorting, grid and table views, and folders.

## Sub-features

- `library.list`: uploaded comics appear with their titles.
- `library.search`: "Search comics" narrows the list by title or author.
- `library.sort`: "Sort comics" reorders the list.
- `library.view`: the "Library view" group switches between Grid and Table.

## How to get to it (user POV)

- Sign in: the library is the landing page.
- The "My Comics" link in the signed-in header.
- Keyboard: `/` or Ctrl/⌘+K focuses the search box.

## Driving it with Playwright (drive.sh)

Preconditions: signed in as the fixture user, with at least one run-tagged
comic uploaded by the [upload](./upload.md) recipe.

`scripts/drive.mjs` step 3 covers `library.list`. Search, sort and views have
no driver yet; write one from these handles.

- List: `goto /dashboard`; the region `[aria-label="Library results"]`
  contains each run-tagged title.
- Search: fill the searchbox named "Search comics" with the run id → only
  run-tagged comics remain in "Library results"; the button "Clear search and
  tag filters" restores the full list.
- Sort: `selectOption` on the select named "Sort comics" with `title-desc` →
  run-tagged titles appear in reverse order of `title-asc`.
- View: in the group named "Library view", click "Table" → it has
  `aria-pressed="true"` and the comics render as table rows with
  "Read <title>" links; "Grid" switches back.

## Gotchas

- Comics from earlier runs are still there; always filter on the run id.
- A comic tagged `Archived` is hidden from the default view by design.
- The Grid/Table choice is not saved: a reload returns to Grid. Do not report
  that as a regression.
- Search queries the server across the whole library and shows
  "Searching the whole library…" while it runs; wait for it to disappear.
