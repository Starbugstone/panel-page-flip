#!/usr/bin/env bash
set -euo pipefail
umask 077
repo=$(pwd -P)
tmp=$(mktemp -d "$HOME/ppf-hooks-XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
php_bin=$(command -v php)
mkdir -p "$tmp/bin" "$tmp/checkout/scripts" "$tmp/.htpasswds/staging"
git init -q "$tmp/checkout"
cp -R scripts/o2switch "$tmp/checkout/scripts/"
printf 'fixture:password-hash\n' > "$tmp/.htpasswds/staging/passwd"
export PPF_TEST_REPO="$repo" PPF_TEST_LOG="$tmp/events"
export PATH="$tmp/bin:$PATH"

cat > "$tmp/composer.php" <<'PHP'
<?php
$expected = ['install', '--no-dev', '--prefer-dist', '--no-interaction', '--no-scripts', '--no-plugins', '--optimize-autoloader'];
$args = array_slice($argv, 1);
$workingDirectory = substr($args[1], strlen('--working-dir='));
array_splice($args, 1, 1);
if ($args !== $expected || !is_file("$workingDirectory/composer.lock")) exit(1);
$vendor = getenv('PPF_TEST_REPO').'/backend/vendor';
mkdir("$workingDirectory/vendor/symfony/runtime/Internal", 0700, true);
copy("$vendor/symfony/runtime/Internal/autoload_runtime.template", "$workingDirectory/vendor/symfony/runtime/Internal/autoload_runtime.template");
symlink("$vendor/autoload.php", "$workingDirectory/vendor/autoload.php");
PHP
cat > "$tmp/bin/npm" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == --prefix && -f "$2/package-lock.json" ]]
cd "$2"
shift 2
if [[ "$1" == ci ]]; then
  [[ "$2 $3 $4" == '--include=dev --ignore-scripts --cache' ]]
else
  [[ "$*" == 'run build' && "$APP_URL" == "$PPF_TEST_URL" ]]
  mkdir -p dist/assets
  printf '%s\n' "$APP_URL" > dist/index.html
  printf 'current chunk\n' > dist/assets/Page-new.js
  printf 'User-agent: *\nAllow: /\n' > dist/robots.txt
fi
SH
cat > "$tmp/bin/mariadb-dump" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == --defaults-file=* && ${!#} == ppf_fixture ]]
options=${1#--defaults-file=}
[[ $(stat -c %a "$options") == 600 ]]
grep -q '^user="fixture_user"$' "$options"
printf 'dump\n' >> "$PPF_TEST_LOG"
printf 'CREATE TABLE fixture (id int);\n'
[[ -z ${PPF_TEST_FAIL_DUMP:-} ]]
SH
chmod +x "$tmp/bin/"*

for target in preprod production; do
  root="$tmp/$target"
  bash "$tmp/checkout/scripts/o2switch/install-$target.sh" "$root" "$php_bin"
  url=https://comics.starbugstone.com
  [[ "$target" == production ]] || url=https://dev.comics.starbugstone.com
  PPF_TEST_URL=$url
  export PPF_TEST_URL
  if [[ "$target" == preprod ]]; then
    sed -i "s|/home/[^\"]*/.htpasswds/panel-page-flip-staging/passwd|$tmp/.htpasswds/staging/passwd|" "$root/control/config.json"
  fi

  mkdir -p "$root/shared/uploads/comics/1" "$root/shared/quarantine/comics" "$root/builds/source/"{backend/bin,backend/public,frontend}
  printf 'original comic\n' > "$root/shared/uploads/comics/1/book.cbz"
  printf 'quarantined comic\n' > "$root/shared/quarantine/comics/book.cbz"
  src="$root/builds/source"
  touch "$src/backend/composer.lock" "$src/frontend/package-lock.json"
  cp backend/public/.htaccess "$src/backend/public/.htaccess"
  cat > "$src/backend/bin/console" <<'PHP'
<?php
$shared = realpath(dirname(__DIR__).'/../../shared');
if (getenv('APP_ENV') !== 'prod' || getenv('APP_DEBUG') !== '0'
    || !is_link(dirname(__DIR__).'/.env.local') || !glob("$shared/backups/*/database.sql")) {
    exit(1);
}
file_put_contents(getenv('PPF_TEST_LOG'), $argv[1]."\n", FILE_APPEND);
PHP

  release="$root/releases/new"
  bash "$root/control/build-panel.sh" "$src" "$release" "$php_bin" "$tmp/composer.php"
  grep -Fxq "$url" "$release/public/index.html"
  "$php_bin" -l "$release/vendor/autoload_runtime.php"
  [[ -f "$release/public/.htaccess" && ! -e "$release/.env.local" && ! -e "$release/public/uploads" ]]

  prepare() {
    bash "$root/control/prepare-panel.sh" "$release" "$root/shared" "$php_bin"
  }
  reset_release() {
    rm -rf "${release:?}/var" "$release/.env.local"
    cp backend/public/.htaccess "$release/public/.htaccess"
  }
  : > "$PPF_TEST_LOG"
  if prepare > "$tmp/failure" 2>&1; then
    printf 'Placeholder runtime unexpectedly accepted\n' >&2; exit 1
  fi
  grep -Fq 'APP_SECRET' "$tmp/failure"
  [[ ! -s "$PPF_TEST_LOG" ]]

  reset_release
  cat > "$root/shared/.env.local" <<ENV
APP_ENV=prod
APP_DEBUG=0
APP_URL=$url
APP_SECRET=$("$php_bin" -r 'echo bin2hex(random_bytes(32));')
APP_DATA_KEY=$("$php_bin" -r 'echo bin2hex(random_bytes(32));')
DATABASE_URL='mysql://fixture_user:fixture%23value@127.0.0.1:3306/ppf_fixture?serverVersion=8.0.40&charset=utf8mb4'
COMICS_DIRECTORY=$root/shared/uploads/comics
ADSENSE_ENABLED=false
GOOGLE_ANALYTICS_ENABLED=false
MAILER_DSN=null://null
MAILER_FROM_ADDRESS=fixture@ppf.invalid
STAGING_ISOLATION_CONFIRMED=1
ENV
  if [[ "$target" == preprod ]]; then
    cp "$root/shared/.env.local" "$tmp/staging-runtime"
    sed -i 's/^ADSENSE_ENABLED=false/ADSENSE_ENABLED=true\nADSENSE_CLIENT=ca-pub-1234567890123456/' "$root/shared/.env.local"
    if prepare > "$tmp/failure" 2>&1; then
      printf 'Staging enabled ads\n' >&2; exit 1
    fi
    grep -Fq 'Staging requires' "$tmp/failure"
    [[ ! -s "$PPF_TEST_LOG" ]]
    cp "$tmp/staging-runtime" "$root/shared/.env.local"
    reset_release
  fi

  if PPF_TEST_FAIL_DUMP=1 prepare > "$tmp/failure" 2>&1; then
    printf 'Failed dump unexpectedly allowed migration\n' >&2; exit 1
  fi
  grep -Fq 'Database backup failed' "$tmp/failure"
  [[ $(cat "$PPF_TEST_LOG") == dump && -z $(ls -A "$root/shared/backups") ]]
  reset_release
  : > "$PPF_TEST_LOG"

  previous="$root/releases/previous"
  mkdir -p "$previous/public/assets"
  touch "$previous/deployment.json"
  printf 'Page-old.js\n' > "$previous/deploy-assets.txt"
  printf 'previous\n' > "$previous/public/assets/Page-old.js"
  printf 'older than retention\n' > "$previous/public/assets/Page-expired.js"
  prepare
  printf '%s\n' dump doctrine:migrations:migrate app:migrate-dropbox-tokens app:backfill-comic-file-size cache:clear cache:warmup |
    diff - "$PPF_TEST_LOG"
  snapshots=("$root"/shared/backups/*)
  [[ ${#snapshots[@]} == 1 && -s "${snapshots[0]}/database.sql" ]]
  [[ ! -e "${snapshots[0]}/client.cnf" ]]
  cmp "$root/shared/uploads/comics/1/book.cbz" "${snapshots[0]}/uploads/comics/1/book.cbz"
  cmp "$root/shared/quarantine/comics/book.cbz" "${snapshots[0]}/quarantine/comics/book.cbz"
  [[ $(readlink "$release/.env.local") == "$root/shared/.env.local" ]]
  for directory in quarantine upload-staging log page-cache; do
    [[ $(readlink "$release/var/$directory") == "$root/shared/$directory" ]]
  done
  # Generated pages are rebuildable, so they stay out of the private snapshots.
  [[ ! -e "${snapshots[0]}/page-cache" ]]
  [[ ! -e "$release/public/uploads" && -f "$release/public/assets/Page-old.js" ]]
  [[ ! -e "$release/public/assets/Page-expired.js" ]]
  if [[ "$target" == preprod ]]; then
    grep -Fxq 'Disallow: /' "$release/public/robots.txt"
    grep -Fxq "AuthUserFile \"$tmp/.htpasswds/staging/passwd\"" "$release/public/.htaccess"
  else
    grep -Fxq 'Allow: /' "$release/public/robots.txt"
    cmp backend/public/.htaccess "$release/public/.htaccess"
  fi
done
printf 'Build, shared storage, staging restrictions, backup and migration hooks passed.\n'
