# Upload a comic

A signed-in user uploads a comic file with a title from `/upload`, or queues
many files at `/upload/bulk`, and the comic appears in their library. Only
formats an admin has enabled are accepted.

## Sub-features

- `upload.single.cbz`: upload a CBZ with a custom title from `/upload`.
- `upload.single.pdf`: upload a PDF once an admin has enabled it.
- `upload.gate`: a disabled format is refused before submission.
- `upload.bulk`: queue several files at `/upload/bulk` and see each result.

## How to get to it (user POV)

- Header link "Upload Comic" (`/upload`).
- The "Upload" button in the library toolbar.
- Header link "Bulk Upload" (`/upload/bulk`).

## Driving it with Playwright (drive.sh)

Preconditions: signed in as the fixture user; for PDF, the
[admin formats](./admin-formats.md) recipe has enabled PDF.

`scripts/drive.mjs` steps 1–3 cover the single path; `scripts/bulk-upload.mjs`
covers the queue.

- Single upload: `goto /upload`; `setInputFiles` on the first
  `input[type="file"]` with `/fixtures/Navigator Test CBZ.cbz`; fill
  `input#title` (or `input[name="title"]`) with a run-tagged title; wait until
  the button named exactly "Upload Comic" is enabled, then click it → after the
  upload completes, `/dashboard` shows the tagged title.
- Persistence: `GET /api/comics` from the page lists the tagged title with
  `pageCount` 3 and the right `sourceType`.
- Gate: with PDF disabled, set the PDF fixture on the input → "Upload Comic"
  never enables. With PDF enabled, it does.
- Bulk: `bulk-upload.mjs` queues the fixtures and prints every
  `/api/comics/upload/*` response with its status and body; every file ends
  with a 2xx finalisation and appears in the library.

## Gotchas

- The upload button stays disabled for a refused file without any message, so
  a blind click looks like a timeout. Wait for it to enable.
- `drive.mjs` waits a fixed 9 s after submitting. Large files need longer;
  wait for the library entry instead of the clock when you adapt it.
- Uploads 500 with `mkdir(): Permission denied` when `/tmp/comic_uploads` in
  the php container is root-owned; `up.sh` repairs it.
- The bulk queue shows only "Failed" on error; the response bodies in the
  transcript are the diagnosis.
