/**
 * Prove password sign-in end to end: the route guard, a rejected password, a
 * real session, and logout ending it.
 *
 *   .claude/skills/verify-panel-page-flip/scripts/drive.sh \
 *     .claude/skills/verify-panel-page-flip/scripts/sign-in.mjs
 *
 * Spends two login-limiter attempts (the wrong password and the real one).
 */
import { chromium } from 'playwright';
import fs from 'node:fs';

const BASE = process.env.APP_BASE || 'http://nginx';
const SHOTS = '/out';
// Fixture logins come from var/verify/accounts.env, which up.sh writes and
// drive.sh loads. A literal password in a committed file is what secret
// scanners exist to catch, and they are right to catch it.
const USER_EMAIL = process.env.PPF_USER_EMAIL;
const USER_PASSWORD = process.env.PPF_USER_PASSWORD;
if (!USER_EMAIL || !USER_PASSWORD) {
  console.error('Fixture credentials are not set. Run up.sh, then run this through drive.sh.');
  process.exit(2);
}

const errors = [];
const netFail = [];
const step = (m) => console.log(`\n=== ${m} ===`);
const ok = (m) => console.log(`  PASS  ${m}`);
const bad = (m) => { console.log(`  FAIL  ${m}`); errors.push(m); };

const browser = await chromium.launch({ args: ['--no-sandbox'] });
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const page = await ctx.newPage();

// The browser also logs the wrong-password 401 to the console; that one is the
// point of step 2, so it is not reported as a problem.
page.on('console', (m) => {
  if (m.type() !== 'error') return;
  if (/\/api\/login$/.test(m.location()?.url || '')) return;
  netFail.push(`console: ${m.text()}`);
});
page.on('response', (r) => {
  // The wrong-password attempt is an expected 401; anything else at 4xx/5xx is
  // worth a look.
  if (r.url().startsWith(BASE) && r.status() >= 400 && new URL(r.url()).pathname !== '/api/login') {
    netFail.push(`${r.status()} ${r.url()}`);
  }
});

let shotNo = 0;
const shot = async (name) => {
  const file = `${String(++shotNo).padStart(2, '0')}-${name}.png`;
  await page.screenshot({ path: `${SHOTS}/${file}` });
  console.log(`  shot: ${file}`);
};

// GET /api/me answers 200 either way: {"user":null} signed out, the account
// signed in. So the session is read from the body, not the status.
const sessionUser = () => page.evaluate(async () => {
  const r = await fetch('/api/me', { credentials: 'include' });
  return r.ok ? ((await r.json()).user?.email ?? null) : `HTTP ${r.status}`;
});

async function submitLogin(email, password) {
  await page.fill('#login-email', email);
  await page.fill('#login-password', password);
  await page.locator('form').filter({ has: page.locator('#login-email') }).locator('button[type="submit"]').click();
}

try {
  step('1. A protected route sends a signed-out visitor to sign in');
  await page.goto(`${BASE}/dashboard`, { waitUntil: 'domcontentloaded' });
  await page.waitForURL((u) => u.pathname === '/login', { timeout: 15000 }).catch(() => {});
  const guarded = new URL(page.url());
  if (guarded.pathname === '/login') ok(`/dashboard redirected to ${guarded.pathname}${guarded.search}`);
  else bad(`/dashboard did not redirect to /login, landed on ${guarded.pathname}`);
  await page.waitForSelector('#login-email', { timeout: 15000 });
  await shot('login-form');

  step('2. A wrong password is rejected');
  await submitLogin(USER_EMAIL, `${USER_PASSWORD}-wrong`);
  const failedToast = page.getByText(/login failed/i).first();
  try {
    await failedToast.waitFor({ state: 'visible', timeout: 10000 });
    ok('"Login Failed" message shown');
  } catch {
    bad('no "Login Failed" message after a wrong password');
  }
  if (new URL(page.url()).pathname === '/login') ok('still on /login'); else bad(`left /login: ${page.url()}`);
  const afterWrong = await sessionUser();
  if (afterWrong === null) ok('no session after the wrong password (/api/me user is null)');
  else bad(`/api/me reported ${afterWrong} after a wrong password`);
  await shot('wrong-password');

  step('3. The right password signs in');
  await page.goto(`${BASE}/login`, { waitUntil: 'domcontentloaded' });
  await page.waitForSelector('#login-email');
  await submitLogin(USER_EMAIL, USER_PASSWORD);
  await page.waitForURL((u) => u.pathname !== '/login', { timeout: 20000 }).catch(() => {});
  const landed = new URL(page.url()).pathname;
  if (landed === '/dashboard') ok('landed on /dashboard'); else bad(`landed on ${landed}, expected /dashboard`);
  const gotIt = page.getByRole('button', { name: /got it/i });
  if (await gotIt.count()) await gotIt.first().click().catch(() => {});
  // Wait for the library requests to finish, or the screenshot shows only the
  // loading skeleton and proves nothing about the signed-in page.
  await page.locator('[aria-label="Library results"]').waitFor({ timeout: 15000 }).catch(() => {});
  await page.waitForLoadState('networkidle', { timeout: 15000 }).catch(() => {});
  await shot('signed-in-library');
  const signedIn = await sessionUser();
  if (signedIn === USER_EMAIL) ok(`/api/me identifies ${signedIn}`);
  else bad(`/api/me after sign-in reported ${signedIn}`);

  step('4. The session survives a reload');
  await page.reload({ waitUntil: 'domcontentloaded' });
  await page.waitForTimeout(1500);
  if (new URL(page.url()).pathname === '/dashboard') ok('still on /dashboard after reload');
  else bad(`reload moved to ${page.url()}`);

  step('5. Logout ends the session');
  const logout = page.getByRole('button', { name: /^logout$/i }).first();
  await logout.click();
  // Logout lands on the sign-in form. Its lazy route briefly shows
  // "Loading page…", so wait for the form itself before the screenshot.
  await page.waitForURL((u) => u.pathname === '/login', { timeout: 15000 }).catch(() => {});
  if (await page.locator('#login-email').waitFor({ timeout: 15000 }).then(() => true, () => false)) {
    ok(`logout landed on the sign-in form (${new URL(page.url()).pathname})`);
  } else bad(`no sign-in form after logout, at ${page.url()}`);
  await shot('after-logout');
  const afterLogout = await sessionUser();
  if (afterLogout === null) ok('/api/me user is null after logout');
  else bad(`/api/me still reported ${afterLogout} after logout`);
  await page.goto(`${BASE}/dashboard`, { waitUntil: 'domcontentloaded' });
  await page.waitForURL((u) => u.pathname === '/login', { timeout: 15000 }).catch(() => {});
  if (new URL(page.url()).pathname === '/login') ok('/dashboard is guarded again after logout');
  else bad(`/dashboard reachable after logout: ${page.url()}`);
} catch (e) {
  bad(`EXCEPTION: ${e.message}`);
  await shot('exception').catch(() => {});
} finally {
  step('SUMMARY');
  console.log(`failures: ${errors.length}`);
  errors.forEach((e) => console.log(`  - ${e}`));
  if (netFail.length) {
    console.log(`\nconsole/network problems (${netFail.length}):`);
    [...new Set(netFail)].slice(0, 25).forEach((e) => console.log(`  - ${e}`));
  } else console.log('\nno console errors, no unexpected 4xx/5xx');
  fs.writeFileSync(`${SHOTS}/result.json`, JSON.stringify({ failures: errors, netFail: [...new Set(netFail)] }, null, 2));
  await browser.close();
  process.exit(errors.length ? 1 : 0);
}
