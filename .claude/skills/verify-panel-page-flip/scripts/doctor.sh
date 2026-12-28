#!/usr/bin/env bash
# Is this checkout's stack worth driving? Read-only: it changes no container,
# row or file, so it is safe to run at any time, against any state.
#
#   doctor.sh
#
# Prints PASS/FAIL per check and exits non-zero on any FAIL. Every FAIL names
# the fix, which is nearly always "run up.sh".
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
EVIDENCE_ROOT="$REPO_ROOT/var/verify"
cd "$REPO_ROOT" || exit 1

# Keeps `docker compose` working around the WSL credential helper; see the file.
# shellcheck source=scripts/docker-cli-env.sh
. "$REPO_ROOT/scripts/docker-cli-env.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n        -> %s\n' "$1" "$2"; failures=$((failures + 1)); }
# check <ok?> <description> <description if failed> <fix>
check() { if [ "$1" -eq 1 ]; then pass "$2"; else fail "$3" "$4"; fi; }
is() { if "$@"; then echo 1; else echo 0; fi; }

if [ ! -f .env ]; then
  fail ".env exists" "run up.sh (it runs scripts/dev-env.sh)"
  exit 1
fi
port() { grep -m1 "^$1=" .env | cut -d= -f2-; }
PROJECT="$(port COMPOSE_PROJECT_NAME)"
APP="http://localhost:$(port NGINX_PORT)"
echo "Checkout  $REPO_ROOT"
echo "Project   $PROJECT"
echo "App       $APP"
echo

# 1. Our containers, not another checkout's.
for svc in database php nginx; do
  if [ -n "$(docker compose ps -q --status running "$svc" 2>/dev/null)" ]; then
    pass "$svc is running in project $PROJECT"
  else
    fail "$svc is running in project $PROJECT" "run up.sh"
  fi
done

php_id="$(docker compose ps -q php 2>/dev/null)"
if [ -n "$php_id" ]; then
  mounted="$(docker inspect "$php_id" --format '{{range .Mounts}}{{if eq .Destination "/var/www/html"}}{{.Source}}{{end}}{{end}}')"
  if [ "$mounted" = "$REPO_ROOT/backend" ]; then
    pass "php mounts this checkout's backend"
  else
    fail "php mounts this checkout's backend (it mounts '$mounted')" \
      "another checkout owns this project name; check .env, see docs/local-docker-environment.md"
  fi
fi

nginx_id="$(docker compose ps -q nginx 2>/dev/null)"
published="$(docker compose port nginx 80 2>/dev/null | sed 's/.*://')"
if [ -n "$published" ] && [ "$published" = "$(port NGINX_PORT)" ]; then
  pass "nginx publishes port $published from .env"
else
  fail "nginx publishes NGINX_PORT=$(port NGINX_PORT) (it publishes '${published:-nothing}')" "run up.sh"
fi

# 2. Usable, not just up.
shell="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$APP/" || true)"
api="$(curl -s --max-time 10 "$APP/api/me" || true)"
check "$(is [ "$shell" = 200 ])" "GET / serves the SPA (200)" "GET / serves the SPA (got $shell)" "run up.sh"
# Signed out, Symfony answers {"user":null}; nginx alone would serve index.html.
case "$api" in *'"user":null'*) api_ok=1 ;; *) api_ok=0 ;; esac
check "$api_ok" "GET /api/me reaches Symfony ({\"user\":null} without a session)" \
  "GET /api/me reaches Symfony (got: ${api:0:80})" "docker compose logs php nginx"

if [ -n "$php_id" ]; then
  if docker compose exec -T php php bin/console doctrine:migrations:up-to-date --no-interaction >/dev/null 2>&1; then
    pass "dev database is at the latest migration"
  else
    fail "dev database is at the latest migration" "run up.sh"
  fi
fi

# 3. The data the drivers need.
db_id="$(docker compose ps -q database 2>/dev/null)"
if [ -n "$db_id" ]; then
  verified="$(docker compose exec -T database sh -lc \
    'mysql -N -uroot -p"$MYSQL_ROOT_PASSWORD" -e "SELECT COUNT(*) FROM ${MYSQL_DATABASE}.user WHERE email IN (\"navtest@example.com\",\"navadmin@example.com\") AND is_email_verified=1;"' 2>/dev/null | tr -d '[:space:]')"
  check "$(is [ "$verified" = 2 ])" "fixture user and admin exist and are verified" \
    "fixture user and admin exist and are verified (found ${verified:-0} of 2)" "run up.sh"
fi
check "$(is [ -f "$EVIDENCE_ROOT/accounts.env" ])" "var/verify/accounts.env exists" "var/verify/accounts.env is missing" "run up.sh"
missing=0
for f in "Navigator Test CBZ.cbz" "Navigator Test PDF.pdf" "Navigator Tagged 007 (1997).cbz"; do
  [ -f "$EVIDENCE_ROOT/fixtures/$f" ] || missing=$((missing + 1))
done
check "$(is [ "$missing" -eq 0 ])" "fixtures present in var/verify/fixtures" \
  "fixtures present in var/verify/fixtures ($missing missing)" "run up.sh"

# 4. The right build. PHP reads ./backend live, but nginx serves a frontend
# built into its image, so a frontend edit after the last up.sh is invisible
# in the browser until the image is rebuilt.
if [ -n "$nginx_id" ]; then
  image="$(docker inspect "$nginx_id" --format '{{.Image}}')"
  built="$(date -d "$(docker image inspect "$image" --format '{{.Created}}')" +%s)"
  inputs=(frontend docker/nginx_frontend backend/config/frontend-routes.json scripts/generate-nginx-routes.mjs)
  newest="$(git log -1 --format=%ct -- "${inputs[@]}")"
  newest_what="last commit touching the frontend"
  while IFS= read -r path; do
    [ -e "$path" ] || continue
    m="$(stat -c %Y "$path")"
    if [ "$m" -gt "$newest" ]; then newest="$m"; newest_what="uncommitted $path"; fi
  done < <(git status --porcelain --untracked-files=all -- "${inputs[@]}" | cut -c4-)
  if [ "$built" -ge "$newest" ]; then
    pass "nginx image is newer than the frontend source"
  else
    fail "nginx image is newer than the frontend source ($newest_what is newer)" \
      "run up.sh to rebuild it; the browser is showing an old frontend"
  fi
fi

echo
if [ "$failures" -eq 0 ]; then
  echo "Healthy: drive it."
else
  echo "$failures check(s) failed: fix them before trusting a drive."
fi
exit "$([ "$failures" -eq 0 ] && echo 0 || echo 1)"
