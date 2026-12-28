# Sign-in and session

A visitor signs in with an email and password at `/login`, lands in their
library, stays signed in across reloads, and signs out from the header.
Signed-out visitors who open a signed-in page are sent to `/login`.

## Sub-features

- `signin.guard`: a signed-out visit to `/dashboard` redirects to `/login`.
- `signin.reject`: a wrong password shows "Login Failed" and creates no session.
- `signin.password`: the right password lands on `/dashboard` with a session.
- `signin.persist`: the session survives a reload.
- `signin.logout`: "Logout" ends the session and the guard applies again.

## How to get to it (user POV)

- Open any signed-in URL (`/dashboard`, `/upload`, `/read/<id>`) while signed out.
- Open `/login` directly, or follow the log-in link on the landing page `/`.
- "Logout" is a button in the signed-in header (in the menu on narrow screens).

## Driving it with Playwright (drive.sh)

Preconditions: baseline state; the limiter has at least two attempts left.

Run `scripts/drive.sh .claude/skills/verify-panel-page-flip/scripts/sign-in.mjs`.

- Guard: `goto /dashboard` → URL path is `/login`, and `#login-email` is visible.
- Reject: fill `#login-email`, fill `#login-password` with a wrong value, click
  the form's `button[type="submit"]` → text "Login Failed" visible; path still
  `/login`; `GET /api/me` returns `{"user":null}`.
- Sign in: the same with `PPF_USER_PASSWORD` → path `/dashboard`;
  `GET /api/me` returns `user.email` equal to `PPF_USER_EMAIL`.
- Persist: reload → path still `/dashboard`.
- Logout: click button "Logout" → lands on `/login` with `#login-email`
  visible; `GET /api/me` returns `{"user":null}`; `goto /dashboard` → path
  `/login`.

## Gotchas

- `GET /api/me` answers 200 whether or not you are signed in; read `user` from
  the body. Only `POST /api/me` (the keep-alive) is protected.
- Unverified accounts are sent to `/email-verification` instead of signing in.
  `up.sh` marks the fixture accounts verified directly in the database because
  no console command does it.
- A 429 on `POST /api/login` is the limiter, not a broken form: the driver just
  waits for a redirect that never comes. Re-run `up.sh`.
- Signed-in pages are lazy routes that show "Loading page…" for a moment
  after navigation. Wait for the destination's own handle (`#login-email`,
  `[aria-label="Library results"]`) before a screenshot, not for the URL.
- The page also offers Google sign-in; it needs OAuth configuration the local
  stack does not have, so it is not driven here.
