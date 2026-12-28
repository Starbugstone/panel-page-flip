# Continuous deployment on O2Switch

O2Switch builds and deploys Panel Page Flip from the exact tip of each target's branch after a
successful **push** run of [Validate Application](../.github/workflows/build-frontend.yml).
The host verifies the repository, workflow, branch, event and SHA. A pull request, a manual CI
run or a passing run for the same SHA on the other branch cannot authorize deployment.
[Controller provenance](../scripts/o2switch/README.md).
Moving the existing production site: [cutover runbook](production-cutover.md).

| Target | Branch | Public URL | Example deployment root |
|---|---|---|---|
| Staging (preprod) | `develop` | `https://dev.comics.starbugstone.com` | `/home/ACCOUNT/apps/panel-page-flip-preprod` |
| Production | `main` | `https://comics.starbugstone.com` | `/home/ACCOUNT/apps/panel-page-flip-production` |

## Install and configure each target

1. Set up staging first. Use a separate Git checkout, database and user, application secrets,
   uploads, backups and cron entry per target. The two checkouts also keep Git's `FETCH_HEAD`
   independent. If the targets share a cPanel account, both run as the same Unix user and can
   read each other's data. Treat development code deployment on that account as production
   access and use dedicated cPanel accounts if you need filesystem isolation. For private
   Git access, use a read-only deploy key and verify GitHub's SSH host key.
2. Select a PHP CLI binary that matches the site's PHP version and extensions. The application
   uses PHP 8.2–8.4 with PDO MySQL, Intl, XML/DOM, Mbstring, Sodium, Zip and GD. Install Composer
   2, Node.js 22.12 or later and npm, `mariadb-dump`, rsync, Git, Bash, tar, flock and GNU timeout.
   Enable PHP's `allow_url_fopen` for the controller's HTTPS checks. Run
   `app:comic-formats:check` after deployment to check the archive and PDF tools.
   [Comic format requirements](comic-formats.md).
3. Switch the dedicated checkouts to their reviewed target branches. In each account, replace
   the sample paths and run the matching command. Fresh installations start with polling
   disabled.

   ```bash
   staging_checkout=/home/ACCOUNT/repositories/panel-page-flip-preprod
   staging_root=/home/ACCOUNT/apps/panel-page-flip-preprod
   php_bin=/ABSOLUTE/PATH/TO/php
   bash "$staging_checkout/scripts/o2switch/install-preprod.sh" "$staging_root" "$php_bin"

   production_checkout=/home/ACCOUNT/repositories/panel-page-flip-production
   production_root=/home/ACCOUNT/apps/panel-page-flip-production
   bash "$production_checkout/scripts/o2switch/install-production.sh" "$production_root" "$php_bin"
   ```

4. In each root, finish the private `control/config.json`. Check the installed repository
   path and URL, set the absolute PHP and Composer executable paths and Node bin directory,
   and optionally set the private `ssh_key` for the outbound Git fetch. The configured
   workflow is `build-frontend.yml`, with `profile=custom`, `health_mode=symfony` and
   `report_github=false`. Put the GitHub API token with repository Actions read access in
   `shared/github-token`. Keep that file, `control/config.json`, the SSH key and
   `shared/.env.local` mode `600`. The control directory and backup copies belong outside
   the document root.
5. Fill in the target's `shared/.env.local`, which every release links as its local Symfony
   configuration. Use `APP_ENV=prod`, `APP_DEBUG=0`, the same `APP_URL` as the controller,
   and real database, mail and application settings. Set the actual database server version
   in `DATABASE_URL` and percent-encode reserved characters in credentials. Configure the
   same PHP environment for CLI and web requests. Transfer existing application secrets
   securely, including the original `APP_DATA_KEY` for an existing database. Generate
   independent keys for new databases. Set AdSense and Analytics in this shared file.
   [Application key](application-data-key.md), [runtime variable reference](../backend/.env.example),
   [advertising](advertising.md) and [analytics](analytics.md).
6. Create `shared/uploads/comics` explicitly. On an existing site, pause web writes and
   maintenance jobs at cutover and copy the old `backend/public/uploads/` contents into
   `shared/uploads/` and `backend/var/quarantine/` into `shared/quarantine/`. Also transfer
   `backend/var/upload-staging/` and `backend/var/log/` when preserving those files.
   Keep the target's `COMICS_DIRECTORY` set to the absolute `shared/uploads/comics` path.
   Verify the PHP account can read and write shared storage. Preserve a matching database
   and files backup before switching the web root.
7. Point the domain's document root to **`<target-root>/current/public`** over HTTPS. This serves
   the same Symfony front controller and frontend asset paths as the old
   `backend/public` layout. Enable Apache rewrites, headers, directory overrides and traversal
   through the `current` symlink. PHP runs as the cPanel application user. Serve the
   current release from this domain before running the first deployment so its health probe
   reaches the same installation. Keep the old site available for recovery during the first
   cutover. [Pinned template host setup guide](https://github.com/Starbugstone/test-auto-deploy/blob/9e94f204b7fcaa68313c09590bd01f1dac22b74c/docs/o2switch-setup.md).

## Staging access and isolation

Use synthetic or sanitized data and independent third-party configuration. In staging
`shared/.env.local`, set `STAGING_ISOLATION_CONFIRMED=1` after checking isolation. Set
`ADSENSE_ENABLED=false`, `GOOGLE_ANALYTICS_ENABLED=false` and `MAILER_DSN=null://null`.
For a reviewed test mail sink, set `STAGING_MAIL_SAFETY_CONFIRMED=1`.

Use cPanel Directory Privacy on a dedicated, non-serving directory to create a staging account
and its Apache password file. Set `staging_auth_file` in the staging `control/config.json` to
the real password-file path under `/home/ACCOUNT/.htpasswds/`. Preserve cPanel's permissions so
Apache can read that file. The staging prepare hook installs Basic authentication in the
release's Apache configuration. Its only anonymous exception is `GET /api/health`, which
the poller calls without credentials. Broad authentication at a parent of the document root
can block that probe. The staging release adds `X-Robots-Tag: noindex, nofollow, noarchive`
and a `robots.txt` that disallows crawling.

## Prove the first release and enable cron

After push CI passes for the target branch, run the following using that target's root and PHP
binary. Use staging first and repeat with production after the staging rollout succeeds.

```bash
root="$staging_root"
"$php_bin" "$root/control/deploy.php" "$root/control/config.json" check
bash "$root/control/run.sh" "$php_bin" deploy
"$php_bin" "$root/control/deploy.php" "$root/control/config.json" status
```

- Check that `current` points at the deployed SHA and HTTPS `GET /api/health?check=first`
  returns HTTP 200, `{"status":"ok"}`, `Cache-Control: no-store` and the matching
  `X-Release-Id`. Inspect private `logs/cron.log` and the release log if deployment fails.
- On staging, verify anonymous `/`, `/api/public-config`, `/robots.txt` and a real
  `/assets/…` response are HTTP 401 with the robots header. Repeat with the staging
  credentials and check `robots.txt` disallows all crawlers. Verify the anonymous
  health request still works.
- Verify login, upload, reading, static asset URLs and that `/uploads/` cannot serve files
  directly. Run `"$php_bin" "$root/current/bin/console" app:comic-formats:check`.
  Verify the paired database and comic file backup can be restored on a disposable
  installation with the matching application key.

Then enable polling and add the printed absolute command to cPanel cron **every minute**.
Use one entry for each root and the PHP path for that site.

```bash
"$php_bin" "$root/control/deploy.php" "$root/control/config.json" enable
printf '/bin/bash %s/control/run.sh %s poll\n' "$root" "$php_bin"
```

Verify the first automatic release via status, the logs and the HTTPS release header.
Schedule the separate [application maintenance jobs](host-maintenance.md) as well.

## Backups, releases and recovery

The preparation hook publishes one private snapshot under `shared/backups/` with the
transactional SQL dump, uploads and quarantined originals before running Doctrine migrations
and data upgrades. Unchanged files are hard-linked to the previous snapshot. Each successful
backup keeps the latest three snapshots subject to a 30-day age cutoff. If you deliberately
deleted every upload and verified the storage is correct, set `ALLOW_EMPTY_UPLOADS=1` for one
deployment in `shared/.env.local` and remove it afterward. Maintain independent
scheduled backups and test restores for low-deploy periods and host failures. A running
application can change files and database rows during a snapshot. Pause writes for a
coordinated cutover or recovery snapshot. In-progress upload chunks persist separately in
`shared/upload-staging/`.

Generated page images live in `shared/page-cache/`, which every release links as
`var/page-cache`. Deleting a comic therefore removes its images for all retained releases, and
a deployment keeps the warm cache. The cache can be rebuilt, so snapshots leave it out.
Releases prepared by hooks that predate this keep a private `var/page-cache` until they are
pruned. After updating the hooks and deploying once, delete that directory from the older
releases under `releases/`. [Page cache](page-derivatives.md#cache-and-invalidation).

PHP can keep a cached copy of the previous release's `public/index.php` for as long as its
process lives, because `opcache.revalidate_path` is off by default. That file therefore reads the
`current` link itself and hands over to the release it names. Keep this check in every release:
the outgoing one performs the handover.

A release retains hashed frontend assets originally shipped by prior retained releases at
their existing URLs. Older tabs and tabs using newer chunks after a rollback may need a reload.
Keep migrations compatible with the previous release. `rollback RELEASE_ID` verifies an earlier
release and disables polling. Restore database and files explicitly if a schema change requires
it. After a failed or interrupted deployment, inspect the active release and private logs, then
use `retry` for a corrected attempt at the same SHA.

To update the installed controller or hooks, disable polling, wait for the deployment to finish,
update that target's checkout to a reviewed commit and rerun its installer. Check configuration
and status before re-enabling. While a deployment holds the lock, `disable`, `retry` and
`rollback` exit nonzero and change nothing; run them again once it has finished. Only the cron
`poll` exits 0 when it skips. Confirm that `status` shows polling disabled before reinstalling
controls.
