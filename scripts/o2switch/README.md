# O2Switch host-pull controller

These eight files are copied byte for byte from the pinned template import in Prospect Hollow
(`af2b0cfa`), which records [Starbugstone/test-auto-deploy at
`9e94f204b7fcaa68313c09590bd01f1dac22b74c`](https://github.com/Starbugstone/test-auto-deploy/tree/9e94f204b7fcaa68313c09590bd01f1dac22b74c)
as their upstream source. The PHP files retain Prospect Hollow's formatting.

- `deploy.php`, `run.sh`, `install.sh`, `configure.php`
- `config.example.json`, `app.env.example`
- `../../tests/o2switch/deploy-test.php`, `../../tests/o2switch/health-test.php`

The pin includes the stale-release grace for cached responses from the previous release, including
HTTP 503. Polling, build isolation, CI eligibility, symlink activation and rollback use the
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
