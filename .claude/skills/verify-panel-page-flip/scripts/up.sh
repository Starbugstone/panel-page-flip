#!/usr/bin/env bash
# Bring this checkout's stack up and seed it so a driver has something to drive.
# Idempotent: safe to re-run, and re-running is how a frontend change reaches
# the browser, because nginx serves a build baked into its image.
#
#   up.sh
#
# Ready means usable: the script returns only once nginx serves the SPA and
# Symfony answers an API request through it, and exits non-zero otherwise.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
EVIDENCE_ROOT="$REPO_ROOT/var/verify"
cd "$REPO_ROOT"

# Keeps `docker compose` working around the WSL credential helper; see the file.
# shellcheck source=scripts/docker-cli-env.sh
. "$REPO_ROOT/scripts/docker-cli-env.sh"
export DOCKER_BUILDKIT=0 COMPOSE_DOCKER_CLI_BUILD=0

say() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
die() { printf '\nup.sh: %s\n' "$1" >&2; exit 1; }

# Without .env this checkout would fall back to Compose's directory-derived
# project name and the default ports, which is how two checkouts end up sharing
# containers. dev-env.sh is idempotent, so running it here costs nothing.
[ -f "$REPO_ROOT/.env" ] || "$REPO_ROOT/scripts/dev-env.sh"
port() { grep -m1 "^$1=" "$REPO_ROOT/.env" 2>/dev/null | cut -d= -f2- || true; }
APP="http://localhost:$(port NGINX_PORT)"

mkdir -p "$EVIDENCE_ROOT"
# down.sh only tears down a stack this skill started. A stack that was already
# running belongs to whoever started it, and stopping it would pull it out from
# under them.
if [ -z "$(docker compose ps -q --status running nginx 2>/dev/null)" ]; then
  date -u +%Y-%m-%dT%H:%M:%SZ > "$EVIDENCE_ROOT/.stack-started-by-verify"
fi

say "Starting containers"
docker compose up -d --build database php nginx mailpit

say "Waiting for MySQL"
mysql_ready=0
for _ in $(seq 1 60); do
  if docker compose exec -T database sh -lc 'mysqladmin ping -h 127.0.0.1 -uroot -p"$MYSQL_ROOT_PASSWORD" --silent' >/dev/null 2>&1; then
    mysql_ready=1
    break
  fi
  sleep 2
done
[ "$mysql_ready" -eq 1 ] || die "MySQL did not answer within two minutes. See: docker compose logs database"

say "Installing backend dependencies"
docker compose exec -T php composer install --no-interaction --no-progress --quiet

say "Applying migrations"
# --allow-no-migration so a database already at the latest version is not an error.
docker compose exec -T php php bin/console doctrine:migrations:migrate --no-interaction --allow-no-migration 2>&1 | tail -2

say "Creating upload directories"
docker compose exec -T php php bin/console app:setup-upload-directories >/dev/null 2>&1 || true
# Console commands and PHP-FPM are the same user now (the host developer's UID,
# see docker-compose.yml), so the staging directory a console command creates is
# already writable by the request that uses it. setup.sh creates them on boot;
# this only covers a directory an upgrade added since the container started.
docker compose exec -T php sh -lc '
  mkdir -p /tmp/comic_uploads public/uploads var/page-cache
  chmod -R u+rwX,g+rwX /tmp/comic_uploads public/uploads var/page-cache
'

# Throwaway accounts in this checkout's local dev database. The passwords live
# here and in the untracked accounts.env below, never in a driver. They must
# pass the account password policy (CommandPasswordUpdater: 12+ characters,
# upper and lower case, a digit and a symbol): app:create-user refuses anything
# weaker, and a refused account used to vanish silently here.
USER_EMAIL=navtest@example.com
USER_PASSWORD='NavTest-Fixture-1!'
ADMIN_EMAIL=navadmin@example.com
ADMIN_PASSWORD='NavAdmin-Fixture-1!'

# create_account <command> <email> <password>
# Creates the account, or resets an existing one to the fixture password so a
# stack seeded by an older version of this script converges too.
create_account() {
  local out
  if ! out="$(docker compose exec -T php php bin/console "$1" "$2" "$3" 2>&1)"; then
    case "$out" in
      *"already exists"*)
        docker compose exec -T php php bin/console app:reset-user-password "$2" "$3" >/dev/null \
          || die "Could not reset the password of $2."
        ;;
      *) printf '%s\n' "$out" >&2; die "Could not create $2." ;;
    esac
  fi
}

say "Creating test accounts"
create_account app:create-user "$USER_EMAIL" "$USER_PASSWORD"
create_account app:create-admin-user "$ADMIN_EMAIL" "$ADMIN_PASSWORD"
# Unverified accounts cannot log in, and there is no console command for it.
docker compose exec -T database sh -lc \
  'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "UPDATE ${MYSQL_DATABASE}.user SET is_email_verified=1 WHERE email IN (\"navtest@example.com\",\"navadmin@example.com\");"' 2>/dev/null
verified="$(docker compose exec -T database sh -lc \
  'mysql -N -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT COUNT(*) FROM ${MYSQL_DATABASE}.user WHERE email IN (\"navtest@example.com\",\"navadmin@example.com\") AND is_email_verified=1;"' 2>/dev/null | tr -d '[:space:]')"
[ "$verified" = 2 ] || die "Expected 2 verified fixture accounts, found ${verified:-0}."

umask 077
cat > "$EVIDENCE_ROOT/accounts.env" <<ACCOUNTS
PPF_USER_EMAIL=$USER_EMAIL
PPF_USER_PASSWORD=$USER_PASSWORD
PPF_ADMIN_EMAIL=$ADMIN_EMAIL
PPF_ADMIN_PASSWORD=$ADMIN_PASSWORD
ACCOUNTS
umask 022

# Repeated driver runs trip the login limiter (5 attempts / 15 minutes), which
# surfaces as a 429 and a login that never completes. Clearing it costs nothing
# and is not something to sit out for a quarter of an hour.
say "Clearing the login rate limiter"
docker compose exec -T php php bin/console cache:pool:clear cache.rate_limiter >/dev/null 2>&1 || true

say "Generating fixtures"
docker compose cp "$SKILL_DIR/scripts/make-fixtures.php" php:/tmp/make-fixtures.php >/dev/null
docker compose exec -T php php /tmp/make-fixtures.php
mkdir -p "$EVIDENCE_ROOT/fixtures"
docker compose cp php:/tmp/fixtures/. "$EVIDENCE_ROOT/fixtures/" >/dev/null

say "Waiting for the app to answer"
# The SPA shell alone proves only nginx. A signed-out GET /api/me answers 200
# with {"user":null} from Symfony, which proves nginx reaches PHP-FPM and the
# kernel boots; nginx alone would serve the SPA's index.html there instead.
app_ready=0
for _ in $(seq 1 30); do
  shell="$(curl -s -o /dev/null -w '%{http_code}' "$APP/" || true)"
  api="$(curl -s "$APP/api/me" || true)"
  if [ "$shell" = 200 ] && [[ "$api" == *'"user":null'* ]]; then
    app_ready=1
    break
  fi
  sleep 2
done
[ "$app_ready" -eq 1 ] || die "The app did not become usable: GET / -> $shell, GET /api/me -> ${api:0:120} (want 200 and {\"user\":null,...})."

cat <<DONE

Ready.

  App        $APP
  Mailpit    http://localhost:$(port MAILPIT_UI_PORT)
  Adminer    http://localhost:$(port ADMINER_PORT)

  accounts   var/verify/accounts.env (user and admin; drive.sh loads it)
  fixtures   var/verify/fixtures/

Check it, then drive it:
  .claude/skills/verify-panel-page-flip/scripts/doctor.sh
  .claude/skills/verify-panel-page-flip/scripts/drive.sh .claude/skills/verify-panel-page-flip/scripts/drive.mjs
DONE
