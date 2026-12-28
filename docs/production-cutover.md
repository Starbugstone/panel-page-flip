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

Run everything in one Bash shell as the cPanel account. Replace the paths with the real ones. If
you open a new shell, run this block again. The helpers print a success message, such as
“files verified”. **If one is missing, stop there.**

`old` is the backend directory of the current site, whose `public/` is the document root.

```bash
set -uo pipefail
umask 077
old=/home/ACCOUNT/sites/comics/backend
root=/home/ACCOUNT/apps/panel-page-flip-production
staging=/home/ACCOUNT/apps/panel-page-flip-preprod
checkout=/home/ACCOUNT/repositories/panel-page-flip-production
php=/ABSOLUTE/PATH/TO/php        # same PHP version as the domain
save=/home/ACCOUNT/cutover-backup
site=https://comics.starbugstone.com
live_db=REPLACE                  # the production database
mkdir -p "$save"
control() { "$php" "$root/control/deploy.php" "$root/control/config.json" "$@"; }

# Row count of every table. Fails instead of printing a partial list.
counts() {
  local table tables n
  tables=$(mariadb --defaults-file="$1" -N "$2" -e 'SHOW TABLES') && [ -n "$tables" ] || return 1
  for table in $tables; do
    n=$(mariadb --defaults-file="$1" -N "$2" -e "SELECT COUNT(*) FROM \`$table\`") || return 1
    echo "$table $n"
  done
}

# Take a new database and upload snapshot, and set $snapshot to it.
take_backup() {
  local before; before=$(ls "$root/shared/backups" 2>/dev/null | grep '^2' | tail -1)
  "$php" "$root/control/panel-runtime.php" "$staging/current" "$root/shared" || return 1
  snapshot=$root/shared/backups/$(ls "$root/shared/backups" | grep '^2' | tail -1)
  [ "$snapshot" != "$root/shared/backups/$before" ] && tail -1 "$snapshot/database.sql" | grep 'Dump completed'
}

# Replace the contents of a database with a snapshot's. restore_database CNF DATABASE SNAPSHOT
restore_database() {
  local drops
  tail -1 "$3/database.sql" | grep -q 'Dump completed' || return 1
  drops=$(mariadb --defaults-file="$1" -N "$2" -e "SELECT CONCAT('DROP TABLE \`', TABLE_NAME, '\`;') FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE()") || return 1
  mariadb --defaults-file="$1" "$2" -e "SET FOREIGN_KEY_CHECKS = 0; $drops" \
    && mariadb --defaults-file="$1" "$2" < "$3/database.sql" && echo "database restored"
}

# Answer 503 to everything. freeze PUBLIC_DIRECTORY SAVED_HTACCESS
freeze() {
  [ -e "$2" ] || cp -p "$1/.htaccess" "$2" || return 1
  { printf 'RewriteEngine On\nRewriteRule ^ - [R=503,L]\n'; cat "$2"; } > "$2.freeze" && cp "$2.freeze" "$1/.htaccess"
}

# Check that the site answers 503, then wait until the application has had no database connection
# for a minute. Requests and jobs that started earlier keep running; a Dropbox sync can take long.
wait_for_writers() {
  local quiet=0 n status
  status=$(curl -s -o /dev/null -w '%{http_code}' "$site/api/me?check=$RANDOM")
  [ "$status" = 503 ] || { echo "STOP: the site answers $status, not 503"; return 1; }
  while [ "$quiet" -lt 12 ]; do
    n=$(mariadb --defaults-file="$save/live.cnf" -N -e "SELECT COUNT(*) FROM information_schema.PROCESSLIST WHERE USER = SUBSTRING_INDEX(USER(), '@', 1) AND ID <> CONNECTION_ID()") || return 1
    if [ "$n" = 0 ]; then quiet=$((quiet + 1)); else quiet=0; echo "$n connection(s) still open"; fi
    sleep 5
  done
  echo "no writers left"
}

# Make TO identical to FROM and prove it. copy_files FROM TO
copy_files() {
  rsync -ac --delete "$1/" "$2/" \
    && (cd "$1" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum) > "$save/uploads.sha256" \
    && (cd "$2" && sha256sum --quiet -c "$save/uploads.sha256") && echo "files verified"
}

# List comics in the live database whose file is absent from the new site. Older comics can be
# stored in either of the other two places, as in ComicService::findComicSource().
missing_files() {
  local dir=$root/shared/uploads/comics owner file id
  mariadb --defaults-file="$save/live.cnf" -N "$live_db" -e 'SELECT owner_id, file_path, id FROM comic' \
    | while IFS=$'\t' read -r owner file id; do
        [ -f "$dir/$owner/$file" ] || [ -f "$dir/$owner/${file##*/}" ] || [ -f "$dir/$file" ] \
          || echo "comic $id has no file"
      done && echo "comics checked"
}
```

## Prepare (no effect on the live site)

1. **Controls.** `checkout` must be a separate clone from staging's, on `main` at the release
   commit. Reinstall even if the target already exists, so its hooks match that commit.
   Configuration is preserved, and polling stays off.

   ```bash
   git -C "$checkout" switch main && git -C "$checkout" pull --ff-only \
     && bash "$checkout/scripts/o2switch/install-production.sh" "$root" "$php" \
     && control status    # "enabled": false
   ```

2. **Private configuration.** In `$root/control/config.json`, `php_bin`, `composer_bin`,
   `node_bin_dir` and `ssh_key` can match staging. `root`, `repository_path`, `branch` (`main`) and
   `url` must not. `check` does not test Composer or the backup tools, so test them here:

   ```bash
   control check     # must end with "passed"
   read -r composer node_dir < <("$php" -r '$c = json_decode(file_get_contents($argv[1]), true); echo $c["composer_bin"], " ", $c["node_bin_dir"], "\n";' "$root/control/config.json")
   "$php" -v; "$php" "$composer" --version; "$node_dir/node" --version
   for tool in mariadb mariadb-dump rsync flock timeout; do command -v "$tool" || echo "MISSING: $tool"; done
   diff "$old/public/.htaccess" "$checkout/backend/public/.htaccess"
   ```

   The `diff` may show only comments, unless the live site uses the older tracked file: then compare
   with `git -C "$checkout" show dcf3da3:backend/public/.htaccess` instead. A line added by cPanel or
   by hand, such as a PHP handler, will not be in the new releases: move it to the domain's settings,
   or to `main`, first.

   The web server's PHP must behave as on staging, which already switches releases correctly. The
   command line and `.user.ini` do not show this, because the web handler may ignore them. Put this in
   a randomly named `.php` file in each document root, open both in a browser, then delete them:

   ```php
   <?php header('Content-Type: text/plain'); header('Cache-Control: no-store'); echo PHP_VERSION, ' ', PHP_SAPI, "\n"; foreach (['opcache.enable', 'opcache.revalidate_path', 'opcache.validate_timestamps', 'opcache.revalidate_freq', 'realpath_cache_ttl'] as $k) echo $k, '=', var_export(ini_get($k), true), "\n";
   ```

   Stop if the values differ. A persistent PHP pool with `opcache.revalidate_path=0` can keep serving
   the previous release through the `current` link; the deployment then times out and restores the old
   code. Equal values are not proof: the first automatic deployment is.

3. **Environment.** Start from the live site's own file. Never copy staging's.

   ```bash
   if [ -e "$old/.env.local.php" ] || [ -e "$old/.env.prod.local" ]; then
     echo "STOP: the live site does not read only .env.local"
   else
     install -m 600 "$old/.env.local" "$root/shared/.env.local" && echo "settings copied"
   fi
   ```

   If it stops, write `shared/.env.local` by hand. `.env.local.php` replaces every other file;
   otherwise, values in `.env.prod.local` override those in `.env.local`. Then edit only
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
   take_backup
   ```

   It must print `Private database and upload backup saved.` and `-- Dump completed`. Fix any reported setting now, not
   during the freeze.

6. **Test the restore.** Create an empty database and user in cPanel for this only. Put that user's
   credentials in `$save/restore.cnf`, and the live site's own database user in `$save/live.cnf`,
   both mode `600`:

   ```ini
   [client]
   host=127.0.0.1
   user=…
   password="…"
   skip-ssl
   ```

   ```bash
   test_db=REPLACE
   restore_database "$save/restore.cnf" "$test_db" "$snapshot" \
     && counts "$save/live.cnf" "$live_db" > "$save/live.counts" \
     && counts "$save/restore.cnf" "$test_db" > "$save/restored.counts" \
     && diff "$save/live.counts" "$save/restored.counts" && echo "restore matches"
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
   freeze "$old/public" "$save/htaccess.old" && wait_for_writers    # must end with "no writers left"
   ```

2. **Final copy and matching backup.** Both describe the same frozen moment.

   ```bash
   copy_files "$old/public/uploads" "$root/shared/uploads" \
     && { [ ! -d "$old/var/quarantine" ] || rsync -a --delete "$old/var/quarantine/" "$root/shared/quarantine/"; } \
     && { [ ! -d "$old/var/log" ] || rsync -a "$old/var/log/" "$root/shared/log/"; } \
     && take_backup && frozen=$save/frozen-${snapshot##*/} && cp -al "$snapshot" "$frozen" \
     && echo "frozen snapshot saved: $frozen"
   ```

   This copy stays after deployments prune their own. Note its name.

   **To abandon the move before step 3**, reopen the old site and re-enable its cron jobs. Do not use
   [Go back](#go-back-to-the-old-site): the new copy may be incomplete, and going back would delete
   the missing comics from the old site.

   ```bash
   cp -p "$save/htaccess.old" "$old/public/.htaccess" && rm "$save/htaccess.old"
   ```

3. **Switch the document root** of `comics.starbugstone.com` in cPanel to
   `$root/current/public`. Keep the domain's PHP version. Wait until `curl -s "$site/"` shows
   “Awaiting first deployment”; deploying earlier fails the health check.

   **If this is a second attempt**, check which release `$root/current` is. If
   `$root/current/public/.htaccess` does not exist, it is still the placeholder: continue as above, but
   run `control retry` in step 4. If it exists, it is the release from the first attempt. Before
   switching the document root, freeze it:

   ```bash
   previous=$(readlink -f "$root/current"); freeze "$previous/public" "$save/htaccess.new"
   ```

   Then switch, and in place of step 4 run the [`control retry` block](#restore-damaged-data). The old
   site also answers 503, so confirm the new document root in cPanel first. If the health check
   fails because the change came late, run the block again.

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

Add only the printed line to cPanel cron for now.

Then merge one small, reviewed change to `main`, such as a dependency patch. Without touching the
host, `X-Release-Id` should change to the new commit a few minutes after its push CI passes, and
`control status` should show `success`. The move is finished only once this has worked.

## Schedule the clean-ups

Do this only after an automatic deployment has worked. Point the application's own
[maintenance jobs](host-maintenance.md) at `$root/current`. The four daily clean-ups are required, but
**do not schedule or run `app:cleanup-personal-data` before the owner has explicitly approved it**. Its
first run deletes the whole backlog: every non-administrator account that has been unverified for more
than 30 days **with its comics**, old audit rows, spent tokens, expired quarantined files, abandoned
partial uploads and file deletions already queued. It has no dry run, and deployments never run it.

Show the owner these totals, taken just before asking. They contain no names or addresses:

```bash
cutoff=$("$php" -r 'echo date("Y-m-d H:i:s", strtotime("-30 days"));') && [ -n "$cutoff" ] \
  && mariadb --defaults-file="$save/live.cnf" "$live_db" -e "SELECT COUNT(*) AS accounts, SUM(comics > 0) AS accounts_with_comics, SUM(comics) AS comics, MIN(created_at) AS oldest, MAX(created_at) AS newest FROM (SELECT u.id, u.created_at, COUNT(c.id) AS comics FROM \`user\` u LEFT JOIN comic c ON c.owner_id = u.id WHERE u.is_email_verified = 0 AND u.created_at < '$cutoff' AND JSON_CONTAINS(u.roles, JSON_QUOTE('ROLE_ADMIN')) = 0 GROUP BY u.id, u.created_at) x"
```

## Recover

**A release fails its health check:** the previous release is restored automatically, and that
commit is not tried again. Fix forward on `main`, or use `control retry` if the cause was on the host.

**A release is healthy but wrong:** `control rollback RELEASE_ID` returns to an earlier release from
`control status` and turns polling off. The database is not changed. Run `control enable` once
`main` is fixed.

### Go back to the old site

Only for a move that printed `frozen snapshot saved` and switched the document root.

The old code works with the migrated database. The release that introduces this deployment adds one
migration, which only removes email addresses from stored share-owner names. Later releases may
differ: check their migrations first.

1. Remove the poller and the application's cron jobs in cPanel, then run `control disable`. If it says
   another command holds the lock, wait for that deployment to finish and run it again.

2. Set the document root back to `$old/public`. The old site is still frozen from the cut-over, so
   this stops all writes. Then copy back the comics uploaded since the move. Do not do this if
   `$root/shared/uploads` is damaged. If the command reports an answer other than 503, cPanel has
   not applied the change yet: wait and run it again.

   ```bash
   wait_for_writers && take_backup && copy_files "$root/shared/uploads" "$old/public/uploads"
   ```

3. Only after `files verified`, open the old site, re-enable its cron jobs, and check sign-in and
   reading:

   ```bash
   cp -p "$save/htaccess.old" "$old/public/.htaccess" && rm "$save/htaccess.old"
   ```

### Restore damaged data

Always restore the database **and** the files from the same snapshot. Restoring only one leaves
comics without files or files without comics. Everything written after that snapshot is lost.

The frozen copy is consistent. A snapshot in `$root/shared/backups/` is newer only if the time in its
name is later than the frozen copy's; the ones from the preparation are older. Each was taken while
the site was running, so a comic deleted at that moment can come back without its file. The last
command lists such comics. Delete one only after confirming that it does not open in the application.

If `$save/live.cnf` was deleted, recreate it first (Prepare, step 6). Remove the poller and the
application's cron jobs in cPanel. Then, on the new site:

```bash
snapshot=REPLACE
previous=$(readlink -f "$root/current")
control disable && freeze "$previous/public" "$save/htaccess.new" && wait_for_writers \
  && restore_database "$save/live.cnf" "$live_db" "$snapshot" \
  && copy_files "$snapshot/uploads" "$root/shared/uploads" \
  && rsync -ac --delete "$snapshot/quarantine/" "$root/shared/quarantine/" \
  && echo "data restored"
```

To cancel while it is still waiting for writers, reopen the site with
`cp -p "$save/htaccess.new" "$previous/public/.htaccess" && rm "$save/htaccess.new"`, then restore the
cron jobs and run `control enable`. Once the database restore has started, finish it.

Only after `data restored`, build and open a new release. This applies any migration newer than the
snapshot:

```bash
previous=$(readlink -f "$root/current")
control retry && [ "$(readlink -f "$root/current")" != "$previous" ] \
  && { [ ! -d "$previous" ] || cp -p "$save/htaccess.new" "$previous/public/.htaccess"; } \
  && rm "$save/htaccess.new" \
  && echo "restored release is live" && missing_files
```

Without `restored release is live`, the site is still frozen. If it was waiting for push CI, get
`main` green and run this second block again. Check the site, then restore the cron jobs and run
`control enable`.

## Clean up

Keep the old site and `$save` until at least one automatic deployment has worked and an
independent backup includes the new location. Then delete `$save/live.cnf`, `$save/restore.cnf` and
every `$save/frozen-*`, which hold all accounts and comics, and archive or remove the old directory.
