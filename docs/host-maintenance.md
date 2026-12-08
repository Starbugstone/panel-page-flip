# Host maintenance

The deployment cron installs releases. Schedule the application commands below separately.
Use the active release's `bin/console`, the site's absolute PHP path and its runtime account.
Replace the example cPanel paths per target. For a manually installed FTP release, use its
`backend/` path as the working directory. Check retention and storage settings for each site.
[O2Switch deployment guide](continuous-deployment.md).

| Command | Suggested cadence | Required? | If it never runs |
|---|---|---|---|
| `app:cleanup-logs` | daily | **Yes** | `var/log/app`, `var/log/security` and `var/log/audit` grow without limit. `*_LOG_RETENTION_DAYS` has no effect |
| `app:cleanup-personal-data` | daily | **Yes** | Audit rows past 12 months, spent verification and reset tokens, unverified accounts older than 30 days and pending file deletions are all kept indefinitely. Quarantined comics are never removed past their 7 days, and abandoned chunked uploads are only reclaimed when their own account next uploads. This is a data-protection obligation, not housekeeping |
| `app:cleanup-expired-shares` | daily | **Yes** | Unanswered invitations keep the email addresses of people who never had an account here. Dead sharing codes are never removed, so the admin table grows for ever |
| `app:cleanup-content-reports` | daily | **Yes** | Closed and rejected reports past retention are kept indefinitely. Open cases and cases on legal hold are never selected |
| `app:dropbox-sync` | every 2 hours | Only with Dropbox | Users import by hand from the Dropbox page. Nothing else is affected |
| `app:cleanup-comics` | never | **No** | Nothing. It quarantines orphaned files, which `app:cleanup-personal-data` deletes after 7 days, and is a manual tool — run `--dry-run` first and look at the output |

The four required jobs are all idempotent, cheap when there is nothing to do,
and safe to run more often than suggested. Stagger them by a few minutes rather
than starting them all on the hour.

> **The sharing cleanup is the one with a visible product consequence.** Dead
> sharing codes are deliberately kept for 30 days past expiry so their owner can
> still see how many people took them up. Without the cron they are kept for
> ever instead, which is a growing table rather than a correctness problem — but
> the expired *invitations* it also removes hold recipient email addresses, and
> those should not outlive the invitation. See
> [DEV_README.md](../DEV_README.md#sharing-codes).

An administrator can run the sharing sweep by hand from **Admin → Sharing
codes → Run cleanup**. That is a fallback for a broken or unconfigured cron, not
a replacement for one: it runs the same service with the same rules, but only
when somebody remembers to press it.

## Dropbox import

Only needed if the instance uses Dropbox imports.

```cron
# crontab -e for the deploy user
0 */2 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:dropbox-sync --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-dropbox.log 2>&1
```

Add `--limit=<n>` to cap how many files each user imports per run, and
`--dry-run` to see what a run would do without importing anything.

## Comic page cache pruning

Generated pages accumulate in `backend/var/page-cache/`. Nothing there is
authoritative — every file can be regenerated from the comic it came from — so
pruning is safe to schedule and is the right answer for a server short of disk,
rather than turning the cache off.

```cron
# crontab -e for the deploy user
30 4 * * 0 cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:comic-pages:prune --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-prune.log 2>&1
```

Reading a page refreshes it, so a library in regular use keeps its pages and
only the ones nobody opens age out. `--max-age-days=<n>` changes the window
(default 30), `--max-age-days=0` keeps every page and only removes those left
behind by deleted comics, and `--dry-run` reports without deleting.

Skipping this cron is not dangerous; the cache simply keeps growing.

## Symfony Messenger consumer

Share invitation notices go to the `share_notifications` transport, which is
**`sync://` by default**: the notice is handled inline, in the request that
created the shares, and no worker is involved. That is deliberate. Nothing else
in this application puts a message on a queue — the mailer routing in
`config/packages/messenger.yaml` is commented out — so an installation that
upgraded into a queued notice *without* also gaining a worker would create
shares and silently never tell anybody.

The guarantee the sharing redesign actually needs holds either way: the notice
is dispatched *after* the shares commit, so a mail server having a bad minute
costs a notification and never a share, and the owner can Resend.

Switching to the queue buys two things — automatic retry, and a response that
does not wait on SMTP. To do it, run a worker **and** point the transport at the
queue:

```dotenv
# shared/.env.local
SHARE_NOTIFICATION_TRANSPORT_DSN=doctrine://default?auto_setup=0
```

The queued message carries share ids and nothing else; the worker reloads the
relationships and mints the invitation links as it writes the mail. That is why a
notice retried an hour later still carries a working link, and why no plaintext
bearer token is ever written to the queue or left in the failure transport.

Systemd unit `/etc/systemd/system/comics-messenger.service`:

```ini
[Unit]
Description=Comics Messenger Worker
After=network.target

[Service]
User=ACCOUNT
WorkingDirectory=/home/ACCOUNT/apps/panel-page-flip-production/current
ExecStart=/usr/bin/php bin/console messenger:consume share_notifications --time-limit=3600 --memory-limit=128M --env=prod
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now comics-messenger
```

## Daily log rotation

The application writes its own daily files and deletes them on its own schedule
— see [docs/security-logging.md](security-logging.md). Schedule the command
that actually applies the retention periods, because nothing else does:

```cron
# crontab -e for the deploy user
15 3 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-logs --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log 2>&1
```

That covers `backend/var/log/app/`, `backend/var/log/security/` and
`backend/var/log/audit/`. Do **not** point logrotate at those subdirectories as
well: the retention there is a year for security and audit records, and a
14-rotation logrotate rule would silently undercut it.

`logrotate` is still the right tool for anything the application does not date
itself — the legacy `prod.log`/`dev.log` at the top of `var/log/`, and the web
server's access logs. `/etc/logrotate.d/comics`:

```
/home/ACCOUNT/apps/panel-page-flip-production/shared/log/*.log {
    daily
    rotate 14
    compress
    missingok
    notifempty
    copytruncate
    su ACCOUNT ACCOUNT
}
```

The glob is deliberately not recursive, so it matches only the files directly in
`var/log/` and leaves the dated subdirectories to `app:cleanup-logs`.

## Retention and privacy cleanups

Schedule all four commands daily.

```cron
# crontab -e for the deploy user
0  3 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-personal-data --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log 2>&1
5  3 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-expired-shares --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log 2>&1
10 3 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-content-reports --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log 2>&1
15 3 * * * cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-logs --env=prod >> /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log 2>&1
```

`app:cleanup-personal-data` removes audit rows past 12 months, spent email
verification and password reset tokens, unverified accounts older than 30 days,
and personal-data export files that were never collected.

`app:cleanup-expired-shares` removes invitations that expired unanswered — they
hold the address of somebody who may never have had an account here — and
sharing codes that died more than 30 days ago. It never touches a live record,
and never the comics somebody claimed through a code.

`app:cleanup-content-reports` removes closed and rejected reports past
`CONTENT_REPORT_RETENTION_DAYS`. It never selects an open case or one on legal
hold; see [docs/content-reporting.md](content-reporting.md#configuration).

All print what they removed. They are quiet by design when there is nothing to
do, so an empty log line is the normal case rather than a sign the job failed.

### Checking scheduled commands

```sh
# Every job the deploy user has
crontab -l

# What the last runs did
tail -n 50 /home/ACCOUNT/apps/panel-page-flip-production/logs/comics-cleanup.log

# Prove a command runs at all under the deploy user's environment
cd /home/ACCOUNT/apps/panel-page-flip-production/current && /ABSOLUTE/PATH/TO/php bin/console app:cleanup-expired-shares --env=prod
```

The usual reason a cron entry silently does nothing is `php` not being on
`PATH` for a non-login shell. Use an absolute interpreter path
(`/usr/bin/php`) if `crontab -l` looks right but the log stays empty.
