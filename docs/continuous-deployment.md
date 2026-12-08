# O2Switch continuous deployment

**Deploy O2Switch** runs the complete [Validate Application workflow](../.github/workflows/build-frontend.yml)
from the triggering revision. It deploys `develop` to `staging` and `main` to
`production` after every validation job succeeds. Pull requests run **Validate
Application** on their own and have no deployment job.

Manual runs of **Deploy O2Switch** default to `validation-only`. Select
`staging` on `develop` or `production` on `main` to deploy the selected branch
head after validation. A mismatched selection runs validation only. GitHub
makes manual dispatch available once the deploy workflow exists on the default
branch. Staging's push trigger can be proved before that first promotion.

## GitHub setup

Before enabling production, choose how staging and production will be isolated.

- **Preferred** — Use separate O2Switch/cPanel accounts with distinct Unix
  users, deploy keys and API tokens. Give each account access only to its own
  checkout, runtime configuration and backups.
- **Shared account** — The staging SSH key and staging PHP code can access the
  production checkout and its `.env.local` when they run as the same Unix
  user. Separate directories, databases and GitHub environments do not change
  those filesystem permissions. Treat write access to `develop` as production
  access. Before enabling production, the owner must apply these settings in
  **Settings → Rules → Rulesets**.
  - Set **protect develop** to **Active** and confirm it targets `develop`.
    Clear **Restrict updates** so reviewed PRs can update the branch.
  - On **protect develop** and **main protection**, enable **Require a pull
    request before merging**, set **Required approvals** to at least **1**,
    enable **Dismiss stale pull request approvals when new commits are pushed**,
    and leave the bypass list empty. Keep **Restrict deletions** and **Block
    force pushes** enabled, and confirm **main protection** is **Active** and
    targets `main`. [GitHub ruleset settings](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets)

In **Settings → Environments**, create `staging` first and restrict its
**Deployment branches and tags** to the branch `develop`. After proving
staging, create `production` and restrict it to `main`. For automatic
production deployment, leave required reviewers and wait timers off on the
production environment and use the protected branch for release review.

Set these variables separately in each environment.

| Variable | Value |
|---|---|
| `APP_URL` | `https://dev.comics.starbugstone.com` for staging and `https://comics.starbugstone.com` for production. Match the application's runtime `APP_URL`. |
| `O2_REMOTE_PATH` | Absolute path to this environment's Git checkout, for example `/home/STAGING_ACCOUNT/apps/staging/panel-page-flip`. |
| `O2_BACKUP_COMMAND` | Absolute path to a server-owned executable that backs up this environment's database and uploads, for example `/home/STAGING_ACCOUNT/bin/backup-comics-staging`. |
| `O2_WEB_USER` | Optional. Runtime owner. Defaults to `O2_SSH_USER`. |
| `O2_WEB_GROUP` | Optional. Runtime group. Defaults to `O2_WEB_USER`. |

Set these encrypted secrets separately in each environment.

| Secret | Value |
|---|---|
| `CPANEL_SERVER` | cPanel hostname without a scheme, port or path. The workflow uses HTTPS on port 2083. |
| `CPANEL_USERNAME` | cPanel account name. |
| `CPANEL_API_TOKEN` | Dedicated API token with access to `SshWhitelist/list`, `add` and `remove`. |
| `O2_SSH_HOST` | SSH hostname. The O2Switch whitelist opens SSH port 22. |
| `O2_SSH_USER` | SSH account authorized to deploy to that checkout. |
| `O2_SSH_PRIVATE_KEY` | Dedicated, unencrypted deploy private key. Authorize its public key on the server. |
| `O2_SSH_KNOWN_HOSTS` | Verified OpenSSH host-key entry for `O2_SSH_HOST`, obtained through a trusted channel. |
| `STAGING_BASIC_AUTH_USERNAME` | Staging only. Dedicated cPanel Directory Privacy smoke-test account. |
| `STAGING_BASIC_AUTH_PASSWORD` | Staging only. The smoke-test account's password. |

After creating each environment in Settings, the owner can set its values
there or use `gh` from the repository. For example, for staging:

```bash
# Replace STAGING_ACCOUNT and file paths with values for this environment.
gh variable set APP_URL --env staging --body 'https://dev.comics.starbugstone.com'
gh variable set O2_REMOTE_PATH --env staging --body '/home/STAGING_ACCOUNT/apps/staging/panel-page-flip'
gh variable set O2_BACKUP_COMMAND --env staging --body '/home/STAGING_ACCOUNT/bin/backup-comics-staging'

# gh prompts for each value. Use local files for multiline SSH material.
for name in CPANEL_SERVER CPANEL_USERNAME CPANEL_API_TOKEN O2_SSH_HOST O2_SSH_USER \
    STAGING_BASIC_AUTH_USERNAME STAGING_BASIC_AUTH_PASSWORD; do
    gh secret set "$name" --env staging
done
gh secret set O2_SSH_PRIVATE_KEY --env staging < /path/to/staging-deploy-key
gh secret set O2_SSH_KNOWN_HOSTS --env staging < /path/to/staging-known-hosts
```

Repeat for `production` with its values and omit the two staging secrets. Keep
database, encryption, mail and third-party application credentials in the
server's runtime configuration.

## O2Switch setup

1. Prepare separate Git checkouts on the corresponding branches. Each checkout
   needs outbound access to GitHub and working PHP CLI, Composer, Git, `flock`,
   Bash and the backup toolchain. Confirm the deploy user's SSH login shell
   interprets Bash quoting, including `$'…'`, when invoking a remote command.
   Confirm that PHP CLI and web PHP use the same application configuration.
   Point the domain's document root at the checkout's `backend/public` and
   set up HTTPS.
2. In each checkout, create `.panel-page-flip-environment` containing the single
   line `staging` or `production`, respectively. Keep the checkout's tracked
   source and `backend/public/.htaccess` clean. The deployed frontend
   `backend/public/index.html` can differ from the tracked development placeholder.
3. Set `APP_ENV=prod`, `APP_DEBUG=0` and the matching `APP_URL` in the server's
   Symfony configuration. Install production Composer dependencies once so the
   deployment can resolve the existing runtime with Symfony Dotenv before backup.
4. Install one executable backup wrapper outside each checkout and web root.
   Set a separate, writable `BACKUP_ROOT` for each environment. Use the backup
   helper supplied by CI so the first release can use the current safeguards
   even when the live checkout still has an older script. For example:

   ```bash
   #!/usr/bin/env bash
   set -euo pipefail
   export BACKUP_ROOT=/home/STAGING_ACCOUNT/backups/panel-page-flip-staging
   exec "${DEPLOY_BACKUP_HELPER:?Set the path to the current backup-comics.sh}"
   ```

   The deploy supplies `APP_DIR`, the effective Symfony database URL, and
   `DEPLOY_BACKUP_HELPER` to this wrapper. For a manual backup test, provide
   `APP_DIR` and set `DEPLOY_BACKUP_HELPER` to a copy of the current
   `scripts/server/backup-comics.sh` on the host. Verify a restore of the
   database and uploads together with the corresponding `APP_DATA_KEY`.
5. Confirm that **Manage API Tokens** is available for your cPanel account.
   On staging first, test whether `SshWhitelist/list` works with the API token
   and cPanel 2FA enabled. The workflow sends the API token only. Confirm with
   O2Switch if a separate one-time code is required or token creation is
   unavailable before proceeding. Review the SSH fingerprint through a trusted
   channel and give the deploy identity access to its checkout.

### Staging isolation and access

- Use a separate database, database credentials, `APP_SECRET`, `APP_DATA_KEY`,
  uploads, cache, logs, third-party credentials and backup root. Use no
  unsanitized production data. Set `STAGING_ISOLATION_CONFIRMED=1` after
  reviewing the separation.
- Set `ADSENSE_ENABLED=false`, `GOOGLE_ANALYTICS_ENABLED=false` and
  `MAILER_DSN=null://null`. A reviewed test mail sink can be used with
  `STAGING_MAIL_SAFETY_CONFIRMED=1`.
- Use cPanel **Directory Privacy** on the staging-only ancestor directory
  (for example `/home/STAGING_ACCOUNT/apps/staging`). Verify Apache applies the
  rules down to `backend/public`. Keep the authentication directives in that
  ancestor's host-owned `.htaccess`. Deployment installs the repository's
  hardened `backend/public/.htaccess` on both environments.
- In the same staging-only Apache configuration, set
  `Header always set X-Robots-Tag "noindex, nofollow, noarchive"` and serve a
  `robots.txt` with `User-agent: *` and `Disallow: /` for the initial manual
  release. CI preserves the staging robots rule. Verify that `/`, `/api/config`
  and the live JavaScript asset return `401` anonymously and load as expected
  with the smoke credentials. The preflight checks these before opening the
  firewall.

## Rollout

1. Complete staging setup and take a verified backup. Deploy staging manually
   once using the SSH guide, set the staging `robots.txt`, then check private
   access, login, upload, reading, and mail isolation.
2. Once this change reaches `develop`, verify that the push validates and
   automatically deploys staging. Review the log for the validated SHA, backup,
   migration and smoke results. Verify the serving site and check that cPanel
   removed both directions of the runner's SSH exception.
3. Configure and verify the production checkout and backup, then populate the
   `production` environment before promoting `develop` to `main`. The first
   push that puts this workflow on `main` can deploy automatically. Verify the
   production SHA, retained chunks, HTTP checks and authenticated application
   smoke tests after that release.

## Deployment and recovery

The frontend build and its SHA/site record come from the same validation run.
The deployment checks all required settings, that record and GitHub's branch
head before contacting O2Switch. Each deployment branch has one running deploy
at a time. GitHub may replace a pending job, and newer runs leave an active
deploy running. The server also takes a per-checkout lock.

The job temporarily whitelists the runner's IPv4 address. It records cleanup
intent after checking that port 22 has no rule for that IP and before requesting
an exception. If cPanel fails to confirm the add, the script checks the list
again and stops before SSH. The cleanup step attempts both directions for that
exact IP and port even after a deploy or smoke failure. The deploy and smoke
step has 35 minutes, with a separate 4-minute cleanup limit within the 50-minute
job. Runner loss, forced termination or a cPanel cleanup error can require
manual cleanup. Check both directions for the IP printed in the log and
inspect the temporary deployment directory if one was created.

The server verifies the identity marker, runtime configuration and branch tip,
then runs the database and uploads backup before changing the live checkout.
It rechecks the branch tip after backup, installs the exact validated SHA,
reapplies the canonical Apache rules and runs the same Composer, migrations,
data upgrades and cache operations as the operator script. The frontend is
installed from the validated build without requiring Node on O2Switch. New
chunks arrive before the HTML switches, and superseded chunks remain available
for the normal retention window. The smoke test checks the live JavaScript
entry point and public API. The deploy is an in-place update and a failure
after checkout may require operator recovery.

For rollback, review the migrations first and prefer a validated revert on the
deployment branch. Database and uploads restoration is an explicit recovery
operation with the matching `APP_DATA_KEY`. For manual recovery see the SSH
guide. Wait for automated deployment to finish before starting a manual one.

- [O2Switch SSH whitelist API](https://faq.o2switch.fr/cpanel/outils/exception-parefeu/)
- [O2Switch cPanel API tokens](https://faq.o2switch.fr/cpanel/securite/token-api-cpanel/)
- [O2Switch Directory Privacy](https://faq.o2switch.fr/cpanel/fichiers/protection-repertoire-web/)
- [Manual SSH deployment](../SSH-deploy.md)
