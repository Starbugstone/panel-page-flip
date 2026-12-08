---
name: verify-panel-page-flip
description: Launch this checkout's Panel Page Flip stack (Symfony API + React SPA behind nginx, in Docker) and drive the web UI with headless Playwright to prove a change works the way a user meets it — sign-in, upload, library, reader, admin formats. Use when asked to run, screenshot or verify the app end to end, or when unit tests (which mock the API) are not enough proof.
---

# Verify Panel Page Flip

The primary surface is the **web app**: a React SPA served by nginx, talking
to a Symfony API over `/api/*`. Unit suites mock that API, so uploading a comic
and reading it is the only thing that exercises PHP, MySQL, GD, the archive
readers and the React reader together — which is where the interesting
failures live. Secondary surfaces (Symfony console commands, the Windows
conversion tool) are not driven by this skill.

Everything runs in **this checkout's own Docker Compose stack**. Each checkout
and worktree gets its own project name and port block from
`scripts/dev-env.sh` (`docs/local-docker-environment.md`), so two checkouts can
be verified side by side. Two drivers against the *same* checkout share its
accounts and login limiter: run them one after another.

All paths below are relative to the repository root.

## 1. Launch

```bash
.claude/skills/verify-panel-page-flip/scripts/up.sh
```

It writes `.env` if the checkout has none, builds and starts `database`, `php`,
`nginx` and `mailpit`, installs backend dependencies, applies migrations to the
dev database, creates two verified accounts, clears the login limiter and
generates fixture comics. It works from an empty database volume and is
idempotent.

**Ready** is the line `Ready.` followed by the app URL, printed only after
`GET /` returns 200 and a signed-out `GET /api/me` returns `{"user":null}`
through nginx (proof that nginx reaches PHP-FPM and the kernel boots). Any other outcome exits non-zero
with the reason.

What it leaves behind, all under the ignored `var/verify/`:

| Path | What |
| --- | --- |
| `var/verify/accounts.env` | `PPF_USER_*` (plain user) and `PPF_ADMIN_*` (admin) logins, mode 600. `drive.sh` loads it. |
| `var/verify/fixtures/` | `Navigator Test CBZ.cbz`, `Navigator Test PDF.pdf` (3 numbered pages each), `Navigator Tagged 007 (1997).cbz` (with ComicInfo.xml). |
| `var/verify/.stack-started-by-verify` | Present only when `up.sh` found the stack stopped. `down.sh` uses it. |

The app URL is `http://localhost:$NGINX_PORT` from `.env`; from a container on
the app network it is `http://nginx`.

**Re-run `up.sh` after any frontend change.** nginx serves a production build
baked into its image (`docker/nginx_frontend/Dockerfile`); only `up.sh`'s
`--build` puts your edit in front of the browser. PHP mounts `./backend` live,
so backend edits need no rebuild.

## 2. Doctor

```bash
.claude/skills/verify-panel-page-flip/scripts/doctor.sh
```

Read-only. Run it first, and again whenever a result looks wrong. It checks:

- `database`, `php` and `nginx` run under this checkout's project name;
- php mounts **this** checkout's `backend/` (a mismatch means another checkout
  owns the project name — the classic "tests disagree with the source" cause);
- nginx publishes the `.env` port; `GET /` is 200 and a signed-out
  `GET /api/me` is Symfony's `{"user":null}`;
- the dev database is at the latest migration;
- both fixture accounts exist and are verified; fixtures and `accounts.env` exist;
- the nginx image is newer than the last commit or uncommitted edit under
  `frontend/`, `docker/nginx_frontend/` and the route manifest — otherwise the
  browser is showing an old frontend.

Every FAIL prints its fix, nearly always "run `up.sh`". Do not drive an
instance that fails the doctor.

## 3. Drive

```bash
.claude/skills/verify-panel-page-flip/scripts/drive.sh <driver.mjs>
```

`drive.sh` runs a Playwright driver in `mcr.microsoft.com/playwright:v1.56.0-noble`
on the app's Docker network (address the app as `http://nginx`), with:

- `/fixtures` — `var/verify/fixtures/`, read-only;
- `/out` — this run's evidence directory;
- `PPF_USER_EMAIL`, `PPF_USER_PASSWORD`, `PPF_ADMIN_EMAIL`, `PPF_ADMIN_PASSWORD`
  from `var/verify/accounts.env` unless already exported.

It exits with the driver's exit code. Drivers print `PASS`/`FAIL` per
assertion and exit 1 on any FAIL.

| Driver | Proves |
| --- | --- |
| `scripts/drive.mjs` | Admin enables PDF; user uploads CBZ + PDF; library lists both; reader pages, keyboard, settings, fit persistence, WebP delivery; non-admin blocked from admin API. The broad smoke run. |
| `scripts/sign-in.mjs` | Protected-route redirect, wrong password rejected, sign-in, session survives reload, logout ends the session. |
| `scripts/mobile-reader.mjs` | The reader on a phone viewport with real touch: swipe, tap zones, pinch, double tap. |
| `scripts/reader-mat-and-spread.mjs` | Reader layout and hit-testing in a browser that really lays out. |
| `scripts/reader-zoom-regressions.mjs` | Zoom regressions found in review. |
| `scripts/bulk-upload.mjs` | The bulk queue, printing every `/api/comics/upload/*` response body — the only way to tell a rejected file from a timed-out one. |
| `scripts/drive-metadata.mjs` | ComicInfo.xml import and metadata suggestions. |

To prove something new, copy the closest driver, keep its `login`, `shot`,
`ok`/`bad` helpers and the `finally` block that writes `result.json`, and
change the middle. The feature map in [`features/`](features/README.md) has
the recipe and stable handles for each mapped feature.

### What a driver has to know about this app

- **Dismiss the cookie banner after logging in** ("Got it") or it covers the
  buttons at the bottom of the page. The `login` helper in the drivers does it.
- **Comics accumulate across runs.** Tag this run's uploads with a run id in
  the title and drive only those, or a re-run silently tests a comic left over
  from last time.
- **So do reader preferences.** They are saved per account; a driver that
  leaves the reader in two-page mode breaks the next driver's page assertions.
  Start any reader driver with `DELETE /api/reader/preferences` (with the
  `X-XSRF-TOKEN` header from the `XSRF-TOKEN` cookie), as `drive.mjs` does.
- **A comic does not open at page 1.** It resumes saved progress. Set
  `#reader-page-input` to 1 before asserting on page 1.
- **Uploads only accept enabled formats.** Only CBZ is enabled on a fresh
  database. The file input silently refuses a disabled extension and the
  submit button never enables — wait for it to enable rather than clicking
  blind, or the failure looks like an unexplained timeout.
- **A disabled control is not always broken.** "Show first page alone"
  (`#reader-cover-alone`) only exists in two-page mode; "Different page size
  here" (`#reader-context-override`) is disabled in continuous mode, the
  default. Prove a gated control comes back when its mode is selected.
- **Each sign-in costs a login-limiter attempt** (5 per 15 minutes). Two or
  three driver runs in a row hit a 429 that looks like a hung login. `up.sh`
  clears it; so does
  `docker compose exec -T php php bin/console cache:pool:clear cache.rate_limiter`.

## 4. Evidence

Every `drive.sh` run writes `var/verify/runs/<UTC time>-<driver>/`:

| File | What |
| --- | --- |
| `*.png` | The driver's screenshots, numbered in step order. |
| `result.json` | `failures` and the console errors and 4xx/5xx responses seen. |
| `transcript.log` | Everything the driver printed, PASS/FAIL lines included. |
| `run.txt` | Driver, commit, number of dirty paths, nginx image id, exit code. |

`drive.sh` prints the directory as its last line. Proof standards:

- **Drive the real user path**: the UI a user clicks, through nginx. No
  test-only endpoints, no setting state from the console when a screen exists
  for it. Calling the app's own API from the page with the session's cookie is
  acceptable only to read back what the UI just did.
- **Capture the action and the resulting state**, not just a final screen:
  a screenshot before and after, plus the PASS line that checked it.
- **Verify the side effect**, not only the pixels: a second read of the stored
  value (reload the page, or `GET` the API) after any mutation.
- **Look at the screenshots.** A blank or login-page frame is a failed launch
  that assertions do not always catch.
- **A FAIL from a missing precondition is a FAIL.** Record the reason in the
  feature's Gotchas; never loosen the assertion to make it pass.
- **Report which entry point you drove.** A feature verified through one path
  is not verified through the others its feature file lists.

## 5. Cleanup

```bash
.claude/skills/verify-panel-page-flip/scripts/down.sh           # remove containers, keep the database
.claude/skills/verify-panel-page-flip/scripts/down.sh --purge   # also delete this checkout's volumes
```

`down.sh` tears down only this checkout's Compose project, and only if `up.sh`
started it (the stack was stopped when `up.sh` ran). A stack that was already
running belongs to someone else's session: it refuses, and `--force` overrides
that deliberately. It never touches `var/verify/runs/`. The Playwright
container is `--rm` and needs no cleanup.

Driver data (accounts, uploaded comics, reader preferences) lives in the
**dev** database, not the `_test` one, so it survives `composer test` and is
removed only by `--purge`.

**In a disposable worktree**, `var/verify/` lives inside the worktree. Copy the
run directories you need to keep out of it *before* `scripts/dev-down.sh` and
`git worktree remove`, which AGENTS.md requires in that order.

## Helpers

All in `scripts/`, all executable, all taking no arguments except where shown:

| Script | Use |
| --- | --- |
| `up.sh` | Launch and seed. Re-run after frontend changes. |
| `doctor.sh` | Read-only health check. |
| `drive.sh <driver.mjs>` | Run one driver; prints its evidence directory. |
| `down.sh [--purge] [--force]` | Tear down what `up.sh` started. |
| `make-fixtures.php` | Fixture generator; `up.sh` copies it into the php container and runs it. |

## Gotchas that have bitten before

- **The Docker credential helper fails under WSL** with `error getting
  credentials`. Every script sources `scripts/docker-cli-env.sh`, which points
  `DOCKER_CONFIG` at `/tmp/ppf-dockercfg` (a `config.json` of `{}`) and links
  `~/.docker/cli-plugins` into it so `docker compose` still exists; `up.sh`
  also disables BuildKit. For a manual `docker compose build`, run
  `. scripts/docker-cli-env.sh` first. If `docker compose` reports
  `unknown shorthand flag: 'd'`, the plugin link is what is missing.
- **Fixture passwords must pass the account policy** (12+ characters, upper
  and lower case, a digit, a symbol). `app:create-user` refuses a weaker one;
  `up.sh` stops with the command's message rather than carrying on without the
  account.
- **`/tmp/comic_uploads` owned by root** makes every upload 500 with
  `mkdir(): Permission denied`. It comes from running console commands as root
  in the php container (`docker compose exec -u root`). `up.sh` restores the
  permissions.
- **There is no PHP on the host.** Run console commands with
  `docker compose exec -T php php bin/console …`. Frontend unit tests,
  `check:csp` and `check:tools` run on the host (`npm` in `frontend/`), not in
  `frontend_dev`, which lacks the repository mounts they need.
- **The `_test` database drifts** from the migrations. Dropping and recreating
  it is the reliable fix; it is rebuilt from migrations.
