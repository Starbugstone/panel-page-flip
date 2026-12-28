# Moving production to automatic deployment

One-time runbook for moving `https://comics.starbugstone.com` from the manually updated site to
the O2Switch host-pull deployment that staging already uses. Afterwards, every commit on `main`
with green push CI deploys itself. [How deployment works](continuous-deployment.md).

The database stays where it is. Comic files are copied, and the old site stays in place as the
way back. All slow reading and copying happens before the freeze. Plan 30 minutes of downtime, of
which about 6 to build the first release. [Time limits](#time-limits) say when to turn back.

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
reviewed=REPLACE                 # full ID of the reviewed commit this runbook was taken from
mkdir -p "$save"
control() { "$php" "$root/control/deploy.php" "$root/control/config.json" "$@"; }

# The same for a deployment. It ignores Ctrl+C and is stopped after $limit, 20 minutes unless set,
# so that it cannot block the way back. If it had already opened a release that it did not finish
# checking, `current` is put back. Once recorded as successful, a release stays.
deploy() (
  trap '' INT
  before=$(readlink "$root/current") || exit 1
  timeout --kill-after=30s "${limit:-20m}" "$php" "$root/control/deploy.php" "$root/control/config.json" "$@" && exit 0
  status=$?
  now=$(readlink "$root/current")
  [ "$now" != "$before" ] || exit "$status"
  recorded=$("$php" -r '$a = json_decode(file_get_contents($argv[1]), true)["attempt"]; echo $a["status"], " ", $a["id"];' "$root/state/state.json")
  if [ "$recorded" = "success ${now##*/}" ]; then
    echo "deployed; only the tidying up was interrupted"; exit 0
  fi
  [ -d "$before/public" ] && rm -f "$root/current.back" && ln -s "$before" "$root/current.back" \
    && mv -T "$root/current.back" "$root/current" && echo "the unfinished release was closed again" \
    || echo "STOP: an unfinished release is open"
  exit "$status"
)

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

# Prove that directories hold the same files. Reads only files not yet hashed, or changed since.
# Write --snapshot= before a directory in shared/backups, and only there.
compare() { "$php" "$save/compare-trees.php" "$save/hashes" "$@"; }

# An empty source is a wrong path or lost storage: never let --delete repeat it.
has_files() { [ -n "$(find "$1" -type f -print -quit)" ] || { echo "STOP: no files in $1"; return 1; }; }

# Make TO identical to FROM and prove it, reading only what changed. sync_files FROM TO
sync_files() { has_files "$1" && rsync -a --delete "$1/" "$2/" && compare "$1" "$2"; }

# The same for damaged files: trusts nothing and reads everything again, which is slow.
copy_files() { has_files "$1" && rsync -ac --delete "$1/" "$2/" && rm -f "$save/hashes" && compare "$1" "$2"; }

# Copy everything that changed since the first copy, then take and check a matching backup.
final_copy() {
  sync_files "$old/public/uploads" "$root/shared/uploads" \
    && { [ ! -d "$old/var/quarantine" ] || rsync -a --delete "$old/var/quarantine/" "$root/shared/quarantine/"; } \
    && { [ ! -d "$old/var/log" ] || rsync -a "$old/var/log/" "$root/shared/log/"; } \
    && take_backup && compare "$old/public/uploads" --snapshot="$snapshot/uploads"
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
   git -C "$checkout" fetch origin && git -C "$checkout" show "$reviewed:scripts/o2switch/compare-trees.php" > "$save/new.php" \
     && [ -s "$save/new.php" ] && "$php" -l "$save/new.php" && mv "$save/new.php" "$save/compare-trees.php" && echo "comparison script installed"
   ```

   Fetching does not move the checkout, which stays on `main`.

   The `diff` may show only comments, unless the live site uses the older tracked file: then compare
   with `git -C "$checkout" show dcf3da3:backend/public/.htaccess` instead. A line added by cPanel or
   by hand, such as a PHP handler, will not be in the new releases: move it to the domain's settings,
   or to `main`, first.

   In cPanel, the production domain must use the same PHP version as staging. Its OPcache settings may
   differ: each release's front controller hands over to the release that `current` names, so a cached
   copy does not hold back a deployment. This needs a `main` commit that contains
   `backend/tests/Unit/Configuration/FrontControllerReleaseSwitchTest.php`.

   A release without it cannot hand over. If one has already served production, restart the site's PHP
   during the freeze, just before deploying the next release. `pkill -u "$USER" lsphp` does that, but
   for **every site on the cPanel account**, staging included, and it cuts off their running requests.
   Agree a moment with the owners of those sites first. The placeholder has no PHP, so a first cut-over
   does not need any of this.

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

4. **First copy of the files.** This and the next step can take hours. Run them in `screen` or
   `tmux`, at a quiet time: they compete with the live site for the disk.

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

   It must print `Private database and upload backup saved.` and `Dump completed`. Fix any reported
   setting now, not during the freeze.

   **If the backup is interrupted**, do not start another one or deploy: both delete the unfinished
   `.partial-` directory. Check that no `rsync` is running, then finish it by hand:

   ```bash
   partial=$(ls -d "$root"/shared/backups/.partial-*); snapshot=${partial/.partial-/}
   [ -d "$partial" ] && [ ! -e "$partial/client.cnf" ] && tail -1 "$partial/database.sql" | grep 'Dump completed' \
     && has_files "$root/shared/uploads" \
     && rsync -a --delete "$root/shared/uploads/" "$partial/uploads/" \
     && rsync -a --delete "$root/shared/quarantine/" "$partial/quarantine/" \
     && mv "$partial" "$snapshot" && echo "snapshot finished"
   ```

   Its database dump is older than its files. It is good for the restore test and for sharing files
   with later snapshots, not for a real restore. Step 7 takes one that is.

   **In both cases, then check all three copies.** This is the slow, complete reading that keeps the
   freeze short. If it is interrupted, run it again: it continues.

   ```bash
   sync_files "$old/public/uploads" "$root/shared/uploads" && compare "$root/shared/uploads" --snapshot="$snapshot/uploads"
   ```

   It must print `files verified` twice. If the second one stops only because comics were uploaded or
   deleted since the backup, continue: step 7 takes a new backup and checks it. For any other
   difference, run `mv "$snapshot" "$snapshot.bad"`, so that no backup reuses it, and investigate.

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
   ```

   The files of this snapshot were already compared in step 5.

   Activity on the live site since the snapshot can explain a small difference. Anything else is a
   stop. Drop the test database afterwards.

7. **Rehearse the freeze** shortly before it, with the site still open. This must take minutes and
   read almost nothing. It must print `files verified` twice; an upload at that very moment can
   prevent it, so repeat it then. If it stays slow or fails, find out why before freezing.

   ```bash
   time final_copy
   ```

8. **Record the way back.** Note the current document root and the PHP version selected for the
   domain. Confirm a JetBackup restore point from today and store `APP_DATA_KEY` somewhere outside
   the host.

## Cut over

### Time limits

Count from the freeze. These are the moments to decide, not promises of when the site is back.

| If this is not done | after | then |
|---|---|---|
| `frozen snapshot saved` | 15 minutes | abandon, as described in step 2: under a minute |
| A healthy first release | 40 minutes | [go back](#go-back-to-the-old-site): usually about 10 minutes |

`deploy` stops itself after 20 minutes; let it. If its terminal is lost, wait until `control disable`
no longer reports a lock before you go back.

A [full restore of damaged files](#restore-damaged-data) reads the whole library several times and can
take hours on a slow disk. It is for damage only, never for a move that is merely late.

### Steps

1. **Freeze.** Disable any cron job that uses the old site, then put it in maintenance:

   ```bash
   freeze "$old/public" "$save/htaccess.old" && wait_for_writers    # must end with "no writers left"
   ```

2. **Final copy and matching backup.** Both describe the same frozen moment.

   ```bash
   final_copy && frozen=$save/frozen-${snapshot##*/} && cp -al "$snapshot" "$frozen" \
     && echo "frozen snapshot saved: $frozen"
   ```

   This copy stays after deployments prune their own. Note its name. A `STOP` that names differing
   files means that the quick copy missed something: abandon the move and investigate.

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
   run `deploy retry` in step 4. If it exists, it is the release from the first attempt. Before
   switching the document root, freeze it:

   ```bash
   previous=$(readlink -f "$root/current"); freeze "$previous/public" "$save/htaccess.new"
   ```

   Then switch, and in place of step 4 run the [`deploy retry` block](#restore-damaged-data)
   with `limit=20m` instead of `limit=4h`. The old
   site also answers 503, so confirm the new document root in cPanel first. If the health check
   fails because the change came late, run the block again.

4. **Deploy once by hand.**

   ```bash
   deploy deploy; control status
   ```

   It takes another backup, applies migrations and keeps the release only if HTTPS reports its ID.
   If it fails, read the newest file in `$root/logs/`, fix the cause and run `deploy retry`, or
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
   wait_for_writers && take_backup && sync_files "$root/shared/uploads" "$old/public/uploads"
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

If `$save/live.cnf` or `$save/compare-trees.php` was deleted, recreate it first (Prepare, steps 6 and 2). Remove the poller and the
application's cron jobs in cPanel. Then, on the new site:

```bash
snapshot=REPLACE
previous=$(readlink -f "$root/current")
[ -f "$save/compare-trees.php" ] && has_files "$snapshot/uploads" && [ -d "$snapshot/quarantine" ] \
  && control disable && freeze "$previous/public" "$save/htaccess.new" && wait_for_writers \
  && restore_database "$save/live.cnf" "$live_db" "$snapshot" \
  && copy_files "$snapshot/uploads" "$root/shared/uploads" \
  && rsync -ac --delete "$snapshot/quarantine/" "$root/shared/quarantine/" \
  && echo "data restored"
```

To cancel while it is still waiting for writers, reopen the site with
`cp -p "$save/htaccess.new" "$previous/public/.htaccess" && rm "$save/htaccess.new"`, then restore the
cron jobs and run `control enable`. Once the database restore has started, finish it.

Only after `data restored`, build and open a new release. This applies any migration newer than the
snapshot. Its backup may have to copy every restored file again, hence the longer limit:

```bash
previous=$(readlink -f "$root/current")
limit=4h deploy retry && [ "$(readlink -f "$root/current")" != "$previous" ] \
  && { [ ! -d "$previous" ] || cp -p "$save/htaccess.new" "$previous/public/.htaccess"; } \
  && rm "$save/htaccess.new" \
  && echo "restored release is live" && missing_files
```

Without `restored release is live`, the site should still be frozen. Run `wait_for_writers` to prove
it. If it reports another answer than 503, as it can after a lost terminal, freeze the open release:

```bash
freeze "$(readlink -f "$root/current")/public" "$save/htaccess.new" && wait_for_writers
```

If it was waiting for push CI, get `main` green. Then run the second block again. Check the site, then
restore the cron jobs and run `control enable`.

## Clean up

Keep the old site and `$save` until at least one automatic deployment has worked and an
independent backup includes the new location. Then delete `$save/live.cnf`, `$save/restore.cnf` and
every `$save/frozen-*` and `$root/shared/backups/*.bad`, which hold all accounts and comics, and archive or remove the old directory.
