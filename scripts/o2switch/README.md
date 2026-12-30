# O2Switch host-pull controller

These eight files are copied from Prospect Hollow at `50613c19`: its pinned
template import (`af2b0cfa`) plus its lock-contention fix for operator commands. The import
records [Starbugstone/test-auto-deploy at
`9e94f204b7fcaa68313c09590bd01f1dac22b74c`](https://github.com/Starbugstone/test-auto-deploy/tree/9e94f204b7fcaa68313c09590bd01f1dac22b74c)
as their upstream source. The PHP files retain Prospect Hollow's formatting.
`deploy-test.php` adds one `clearstatcache()` call before its final `disable` check: without it,
PHP's stat cache can still report the file the child process removed, and the test fails in the
official `php:8.2-cli` image. Every other file matches Prospect Hollow byte for byte at that commit,
except for the fixes below.

`deploy.php` and `deploy-test.php` also have later fixes for links and log files. A commit is refused
before the build starts if it has a link that leads outside the repository or to nothing. The finished
release is checked again, because `backend/` moves there: replace links from `backend/` to the rest of
the repository with real files. Links inside one folder, such as those in `vendor/bin`, are fine.
Cleanup deletes only release logs, and `control.log` rotates at 1 MB. Unlike the template, these link
checks also cover the `custom` build hook.

- `deploy.php`, `run.sh`, `install.sh`, `configure.php`
- `config.example.json`, `app.env.example`
- `../../tests/o2switch/deploy-test.php`, `../../tests/o2switch/health-test.php`

The pin includes the stale-release grace for cached responses from the previous release, including
HTTP 503. While another command holds the deployment lock, a cron `poll` skips and exits 0;
every operator command (`disable`, `retry`, `rollback` and the others) exits nonzero and changes
nothing. Polling, build isolation, CI eligibility, symlink activation and rollback use the
template's implementation.

Panel Page Flip uses the `custom` profile and `symfony` readiness protocol. The
`install-preprod.sh` and `install-production.sh` entry points use `install-panel.sh` and their
target-specific examples. Application behavior lives in `build-panel.sh`, `prepare-panel.sh`,
`panel-runtime.php`, `panel-backup.php` and `staging.htaccess.dist`. The two targets share code
and have independent checkouts, deployment roots, private configuration and cron jobs.
`report_github=false` keeps deployment state in each target's local logs. The generic interactive
configurator is part of the template and supports its built-in profiles. Install this project's
custom profile through the target entry points.

See the [owner setup and rollout guide](../../docs/continuous-deployment.md).
