#!/usr/bin/env bash
# Run a Playwright driver against this checkout's running stack.
#
#   drive.sh path/to/driver.mjs
#
# Each run gets its own evidence directory, var/verify/runs/<UTC time>-<driver>/,
# holding the driver's screenshots and result.json, the full transcript, and
# run.txt (commit, dirty paths, nginx image, exit code). The path is printed at
# the end. The exit code is the driver's.
#
# The Playwright image ships the browsers but not the npm package, so it is
# installed once into a cached directory. The container joins the app's network
# and addresses it as http://nginx.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
DRIVER="${1:-$SKILL_DIR/scripts/drive.mjs}"
IMAGE="mcr.microsoft.com/playwright:v1.56.0-noble"
CACHE="${PPF_PLAYWRIGHT_CACHE:-/tmp/ppf-playwright}"
EVIDENCE_ROOT="$REPO_ROOT/var/verify"

# Keeps `docker compose` working around the WSL credential helper; see the file.
# shellcheck source=scripts/docker-cli-env.sh
. "$REPO_ROOT/scripts/docker-cli-env.sh"

[ -f "$DRIVER" ] || { echo "No such driver: $DRIVER" >&2; exit 1; }

NGINX_ID="$(docker compose --project-directory "$REPO_ROOT" ps -q --status running nginx 2>/dev/null || true)"
[ -n "$NGINX_ID" ] || { echo "This checkout's stack is not running. Run up.sh first." >&2; exit 1; }
NETWORK="$(docker inspect "$NGINX_ID" --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}{{end}}')"

# Fixture credentials come from the untracked file up.sh writes, unless the
# caller exported their own. A literal password in a tracked driver is exactly
# what secret scanning is for, and a scanner is right not to care that this one
# is a throwaway local account.
if [ -z "${PPF_USER_PASSWORD:-}" ] && [ -f "$EVIDENCE_ROOT/accounts.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$EVIDENCE_ROOT/accounts.env"
  set +a
fi

NAME="$(basename "$DRIVER" .mjs)"
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$NAME"
OUT="$EVIDENCE_ROOT/runs/$RUN_ID"
mkdir -p "$CACHE" "$OUT" "$EVIDENCE_ROOT/fixtures"

if [ ! -d "$CACHE/node_modules/playwright" ]; then
  echo "==> Installing the playwright package (first run only)"
  docker run --rm --user "$(id -u):$(id -g)" -e HOME=/pw \
    -v "$CACHE":/pw -w /pw -e PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 "$IMAGE" \
    sh -c "npm init -y >/dev/null 2>&1 && npm i playwright@1.56.0 --no-audit --no-fund >/dev/null 2>&1"
fi

# A per-run copy, so two runs from different checkouts sharing the cache cannot
# swap drivers under each other. It sits next to node_modules so that
# `import 'playwright'` resolves.
RUN_DRIVER="driver-$RUN_ID-$$.mjs"
cp "$DRIVER" "$CACHE/$RUN_DRIVER"
trap 'rm -f "$CACHE/$RUN_DRIVER"' EXIT

{
  echo "driver:       ${DRIVER#"$REPO_ROOT"/}"
  echo "started:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "commit:       $(git -C "$REPO_ROOT" rev-parse HEAD)"
  echo "dirty paths:  $(git -C "$REPO_ROOT" status --porcelain | wc -l)"
  echo "nginx image:  $(docker inspect "$NGINX_ID" --format '{{.Image}}')"
  echo "network:      $NETWORK"
} > "$OUT/run.txt"

# Screenshots land in $OUT on the host bind mount; without --user they arrive
# root-owned and the next run cannot overwrite them.
set +e
docker run --rm --network "$NETWORK" \
  --user "$(id -u):$(id -g)" \
  -v "$CACHE":/pw \
  -v "$EVIDENCE_ROOT/fixtures":/fixtures:ro \
  -v "$OUT":/out \
  -e PPF_USER_EMAIL \
  -e PPF_USER_PASSWORD \
  -e PPF_ADMIN_EMAIL \
  -e PPF_ADMIN_PASSWORD \
  -w /pw "$IMAGE" node "/pw/$RUN_DRIVER" 2>&1 | tee "$OUT/transcript.log"
status="${PIPESTATUS[0]}"
set -e

echo "exit code:    $status" >> "$OUT/run.txt"
echo
echo "Evidence: ${OUT#"$REPO_ROOT"/}"
exit "$status"
