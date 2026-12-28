# Moving production to automatic deployment

One-time runbook for moving `https://comics.starbugstone.com` from the manually updated site to
the O2Switch host-pull deployment that staging already uses. Afterwards, every commit on `main`
with green push CI deploys itself. [How deployment works](continuous-deployment.md).

The database stays where it is. Comic files are copied, and the old site stays in place as the
way back. Plan a write freeze of about 15 minutes: the first release is built while the site
is down.

Do not start the freeze unless every item in [Prepare](#prepare-no-effect-on-the-live-site)
passed. `main` must contain the release that introduces `GET /api/health`, and its **push** run of
Validate Application must be green.

## Paths and helpers

Run everything in one Bash shell as the cPanel account. Replace the paths with the real ones.
`old` is the backend directory of the current site, whose `public/` is the document root.

```bash
set -u
umask 077
old=/home/ACCOUNT/sites/comics/backend
root=/home/ACCOUNT/apps/panel-page-flip-production
staging=/home/ACCOUNT/apps/panel-page-flip-preprod
checkout=/home/ACCOUNT/repositories/panel-page-flip-production
php=/ABSOLUTE/PATH/TO/php        # same PHP version as the domain
save=/home/ACCOUNT/cutover-backup
site=https://comics.starbugstone.com
mkdir -p "$save"
control() { "$php" "$root/control/deploy.php" "$root/control/config.json" "$@"; }
```

## Prepare (no effect on the live site)

1. **Controls.** `checkout` must be a separate clone from staging's, on `main` at the release
   commit. Reinstall even if the target already exists, so its hooks match that commit.
   Configuration is preserved, and polling stays off.

   ```bash
   git -C "$checkout" switch main && git -C "$checkout" pull --ff-only
   bash "$checkout/scripts/o2switch/install-production.sh" "$root" "$php"
   control status    # "enabled": false
   ```

2. **Private configuration.** In `$root/control/config.json`, `php_bin`, `composer_bin`,
   `node_bin_dir` and `ssh_key` can match staging. `root`, `repository_path`, `branch` (`main`) and
   `url` must not. `check` does not test Composer or the backup tools, so test them here:

   ```bash
   control check     # must end with "passed"
   read -r composer node_dir < <("$php" -r '$c = json_decode(file_get_contents($argv[1]), true); echo $c["composer_bin"], " ", $c["node_bin_dir"], "\n";' "$root/control/config.json")
   "$php" -v; "$php" "$composer" --version; "$node_dir/node" --version
   command -v mariadb-dump rsync flock timeout
   ```

   In cPanel, the production domain must use the same PHP version, handler and OPcache settings as
   staging, which already switches releases correctly. A persistent PHP-FPM pool with the default
   `opcache.revalidate_path=0` can keep serving the previous release through the `current` link.
   The deployment then times out and restores the old code.

3. **Environment.** Start from the live site's own file. Never copy staging's.

   ```bash
   [ ! -e "$old/.env.local.php" ] || echo "STOP: the live site reads .env.local.php, not .env.local"
   install -m 600 "$old/.env.local" "$root/shared/.env.local"
   ```

   If it stops, recreate `shared/.env.local` from the values in `.env.local.php`. Then edit only
   these settings:

   | Setting | Value |
   |---|---|
   | `APP_ENV`, `APP_DEBUG` | `prod`, `0` |
   | `APP_URL` | `https://comics.starbugstone.com` |
   | `COMICS_DIRECTORY` | `$root/shared/uploads/comics`, written out in full |
   | `LOGIN_RATE_LIMIT_ENABLED` | remove it, or set `1` |
   | `MAILER_FROM_ADDRESS` | the real sender address |

   `APP_DATA_KEY`, `APP_SECRET` and `DATABASE_URL` must stay identical. A different
   `APP_DATA_KEY` makes stored Dropbox and metadata credentials unreadable. `DATABASE_URL` may use
   only the `serverVersion` and `charset` options. This prints the names of the settings that
   differ, never their values:

   ```bash
   diff <(sort "$old/.env.local") <(sort "$root/shared/.env.local") | sed -n 's/^[<>] *\([A-Za-z_0-9]*\)=.*/\1/p' | sort -u
   ```

4. **First copy of the files.** This shortens the freeze.

   ```bash
   mkdir -p "$root/shared/"{uploads,quarantine,log}
   rsync -a "$old/public/uploads/" "$root/shared/uploads/"
   test -d "$root/shared/uploads/comics" && df -h "$root"
   ```

   Allow free space for one more full copy of the library. Later snapshots share unchanged files.

5. **Validate the configuration and take a real backup.** This is the check the deployment runs
   itself, using staging's built release for its libraries. It reads the production database,
   writes only to `$root/shared/backups/` and prints no secrets.

   ```bash
   "$php" "$root/control/panel-runtime.php" "$staging/current" "$root/shared"
   ```

   It must print `Private database and upload backup saved.` Fix any reported setting now, not
   during the freeze.

6. **Test the restore.** Create an empty database and user in cPanel for this only. Put that user's
   credentials in `$save/restore.cnf` and the live ones in `$save/live.cnf`, both mode `600`:

   ```ini
   [client]
   host=127.0.0.1
   user=…
   password="…"
   skip-ssl
   ```

   ```bash
   live_db=REPLACE; test_db=REPLACE
   snapshot=$(ls -d "$root"/shared/backups/2* | tail -1)
   counts() { mariadb --defaults-file="$1" -N "$2" -e 'SHOW TABLES' | while read -r t; do printf '%s %s\n' "$t" "$(mariadb --defaults-file="$1" -N "$2" -e "SELECT COUNT(*) FROM \`$t\`" </dev/null)"; done; }
   mariadb --defaults-file="$save/restore.cnf" "$test_db" < "$snapshot/database.sql"
   diff <(counts "$save/live.cnf" "$live_db") <(counts "$save/restore.cnf" "$test_db") && echo "restore matches"
   diff -rq "$old/public/uploads" "$snapshot/uploads" && echo "files match"
   ```

   Activity on the live site since the snapshot can explain a small difference. Anything else is a
   stop. Drop the test database afterwards.

7. **Record the way back.** Note the current document root and the PHP version selected for the
   domain. Confirm a JetBackup restore point from today and store `APP_DATA_KEY` somewhere outside
   the host.

## Cut over

1. **Freeze.** Disable any cron job that uses the old site, then put it in maintenance:

   ```bash
   cp -p "$old/public/.htaccess" "$save/htaccess.before"
   { printf 'RewriteEngine On\nRewriteRule ^ - [R=503,L]\n'; cat "$save/htaccess.before"; } > "$save/htaccess.freeze"
   cp "$save/htaccess.freeze" "$old/public/.htaccess"
   curl -s -o /dev/null -w '%{http_code}\n' "$site/api/me"    # 503
   ```

   Wait a minute for running requests and imports to finish.

2. **Final copy and matching backup.** Both describe the same frozen moment.

   ```bash
   rsync -a --delete "$old/public/uploads/" "$root/shared/uploads/"
   [ ! -d "$old/var/quarantine" ] || rsync -a --delete "$old/var/quarantine/" "$root/shared/quarantine/"
   [ ! -d "$old/var/log" ] || rsync -a "$old/var/log/" "$root/shared/log/"
   (cd "$old/public/uploads" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$save/uploads.sha256"
   (cd "$root/shared/uploads" && sha256sum --quiet -c "$save/uploads.sha256") && echo "files verified"
   "$php" "$root/control/panel-runtime.php" "$staging/current" "$root/shared"
   cp -al "$(ls -d "$root"/shared/backups/2* | tail -1)" "$save/frozen"
   tail -1 "$save/frozen/database.sql"    # "-- Dump completed"
   ```

   `$save/frozen` keeps this snapshot after deployments prune their own.

3. **Switch the document root** of `comics.starbugstone.com` in cPanel to
   `$root/current/public`. Keep the domain's PHP version. The site shows “Awaiting first
   deployment” until the next step finishes.

4. **Deploy once by hand.**

   ```bash
   control deploy; control status
   ```

   It takes another backup, applies migrations and keeps the release only if HTTPS reports its ID.
   If it fails, read the newest file in `$root/logs/`, fix the cause and run `control retry`, or
   [go back](#go-back-to-the-old-site).

5. **Check the site.**

   ```bash
   curl -s -D - "$site/api/health?check=$RANDOM"
   for path in / /login /uploads/comics/ /error.php; do curl -s -o /dev/null -w "$path %{http_code}\n" "$site$path"; done
   "$php" "$root/current/bin/console" app:comic-formats:check
   ```

   Expect HTTP 200, `{"status":"ok"}` and an `X-Release-Id` that starts with the `main` commit. The
   paths should answer 200, 200, 403 and 404. In a browser, sign in with an existing account, open an old comic,
   check its cover, upload a small test comic, read it and delete it. Check that Dropbox and
   metadata credentials still show as configured, and that a password-reset email arrives.

## Turn on automatic deployment

```bash
control enable
printf '* * * * * /bin/bash %s/control/run.sh %s poll\n' "$root" "$php"
```

Add the printed line to cPanel cron. Point the application's own
[maintenance jobs](host-maintenance.md) at `$root/current`. The four daily clean-ups are required.

Then merge one small, reviewed change to `main`, such as a dependency patch. Without touching the
host, `X-Release-Id` should change to the new commit a few minutes after its push CI passes, and
`control status` should show `success`. The move is finished only once this has worked.

## Recover

**A release fails its health check:** the previous release is restored automatically, and that
commit is not tried again. Fix forward on `main`, or use `control retry` if the cause was on the host.

**A release is healthy but wrong:** `control rollback RELEASE_ID` returns to an earlier release from
`control status` and turns polling off. The database is not changed. Run `control enable` once
`main` is fixed.

### Go back to the old site

The old code works with the migrated database. The release that introduces this deployment adds one
migration, which only removes email addresses from stored share-owner names. Later releases may
differ: check their migrations first.

```bash
control disable
rsync -a --delete "$root/shared/uploads/" "$old/public/uploads/"
cp -p "$save/htaccess.before" "$old/public/.htaccess"
```

Set the document root back to `$old/public`, re-enable its cron jobs and check sign-in and reading.
The `rsync` keeps comics uploaded since the move. Run it only if `$root/shared/uploads` is intact.

**Data is damaged:** freeze writes first, then restore the database **and** files from the same
snapshot, `$save/frozen` or one in `$root/shared/backups/`. Restoring only one leaves comics without
files or files without comics. Everything written after that snapshot is lost.

## Clean up

Keep the old site and `$save` until at least one automatic deployment has worked and an
independent backup includes the new location. Then delete `$save/live.cnf` and
`$save/restore.cnf`, and archive or remove the old directory.
