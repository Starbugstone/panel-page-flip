#!/usr/bin/env bash
# Tear down the stack up.sh started for verification. Evidence under
# var/verify/ is never touched.
#
#   down.sh           stop and remove the containers, keep the database
#   down.sh --purge   also delete this checkout's volumes (scripts/dev-down.sh)
#   down.sh --force   tear down even though up.sh did not start the stack
#
# A stack that was already running when up.sh ran belongs to whoever started
# it, so without --force this refuses to stop it.
set -euo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="$(cd "$SKILL_DIR/../../.." && pwd)"
EVIDENCE_ROOT="$REPO_ROOT/var/verify"
MARKER="$EVIDENCE_ROOT/.stack-started-by-verify"
cd "$REPO_ROOT"

# Keeps `docker compose` working around the WSL credential helper; see the file.
# shellcheck source=scripts/docker-cli-env.sh
. "$REPO_ROOT/scripts/docker-cli-env.sh"

purge=0 force=0
for arg in "$@"; do
  case "$arg" in
    --purge) purge=1 ;;
    --force) force=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [ -z "$(docker compose ps -aq 2>/dev/null)" ]; then
  rm -f "$MARKER"
  echo "No containers in this checkout's stack: nothing to tear down."
  echo "Evidence kept in ${EVIDENCE_ROOT#"$REPO_ROOT"/}/runs/"
  exit 0
fi

if [ ! -f "$MARKER" ] && [ "$force" -eq 0 ]; then
  echo "up.sh did not start this stack; it was already running. Leaving it up." >&2
  echo "Pass --force if you mean to stop it anyway." >&2
  exit 1
fi

if [ "$purge" -eq 1 ]; then
  "$REPO_ROOT/scripts/dev-down.sh"
else
  # Only this checkout's Compose project, by its .env project name. Never by
  # container or process name: other checkouts run the same images.
  docker compose down --remove-orphans
fi
rm -f "$MARKER"

echo "Evidence kept in ${EVIDENCE_ROOT#"$REPO_ROOT"/}/runs/"
