#!/usr/bin/env bash
# Destroy this checkout's stack: containers, network, and the named volumes
# holding its database and Symfony cache.
#
# Run this before deleting a worktree. A removed worktree leaves its containers
# running and its volumes on disk with nothing left pointing at them, and the
# bind mounts keep the deleted directory alive from the daemon's side.
#
#   dev-down.sh            containers, network and volumes for this checkout
#   dev-down.sh --keep-data  leave db_data and php_cache in place
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# Keeps `docker compose` working around the WSL credential helper; see the file.
# shellcheck source=scripts/docker-cli-env.sh
. "$REPO_ROOT/scripts/docker-cli-env.sh"

VOLUMES="-v"
if [ "${1:-}" = "--keep-data" ]; then
  VOLUMES=""
fi

PROJECT="$(grep -m1 '^COMPOSE_PROJECT_NAME=' .env 2>/dev/null | cut -d= -f2- || true)"
echo "==> Removing stack for ${PROJECT:-<no .env; using directory default>}"

# shellcheck disable=SC2086
docker compose down $VOLUMES --remove-orphans

echo "Done."
