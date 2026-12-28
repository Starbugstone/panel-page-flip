#!/usr/bin/env bash
#
# Tests for scripts/docker-cli-env.sh, the DOCKER_CONFIG workaround every local
# Docker helper sources (dev-down, dev-gc, fix-ownership and the verification
# skill). It once hid user-installed CLI plugins, so `docker compose` stopped
# existing inside those helpers on any machine where Compose is a plugin in
# ~/.docker/cli-plugins.
#
# The cases run against a temporary HOME and config directory, so the real
# /tmp/ppf-dockercfg and ~/.docker are never touched. The last case also runs
# the real Docker CLI when there is one.
#
# Usage: ./test-docker-cli-env.sh

set -uo pipefail

tests_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
helper="$(dirname -- "$tests_dir")/docker-cli-env.sh"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT

passed=0
failed=0
ok() { printf '  ok    %s\n' "$1"; passed=$((passed + 1)); }
not_ok() { printf '  FAIL  %s\n' "$1"; failed=$((failed + 1)); }
# expect <description> <failure message> <command...>
expect() {
  local description="$1" failure="$2"
  shift 2
  if "$@"; then ok "$description"; else not_ok "$failure"; fi
}

# Source the helper in a clean subshell and print what it left behind. The
# single-quoted scripts below are meant to expand in that child shell, where
# $0 is the helper's path, not in this one.
# shellcheck disable=SC2016
run_helper() {
  env -i PATH="$PATH" HOME="$1" PPF_DOCKER_CONFIG_DIR="$2" ${3:+DOCKER_CONFIG="$3"} \
    bash -c '. "$0"; printf "%s\n" "$DOCKER_CONFIG"' "$helper"
}

echo "docker-cli-env.sh"

# 1. Plugins in the user's directory are reachable from the throwaway config.
home="$sandbox/home1"; cfg="$sandbox/cfg1"
mkdir -p "$home/.docker/cli-plugins"
printf '#!/bin/sh\n' > "$home/.docker/cli-plugins/docker-compose"
chmod +x "$home/.docker/cli-plugins/docker-compose"
exported="$(run_helper "$home" "$cfg")"
expect "exports the throwaway directory" "exported '$exported', want '$cfg'" \
  [ "$exported" = "$cfg" ]
expect "writes a config.json with no credential helper" "config.json is '$(cat "$cfg/config.json" 2>/dev/null)'" \
  [ "$(cat "$cfg/config.json" 2>/dev/null)" = '{}' ]
expect "user plugins are visible through the throwaway config" "docker-compose plugin is not reachable at $cfg/cli-plugins" \
  [ -x "$cfg/cli-plugins/docker-compose" ]

# 2. Idempotent: a second run, as every helper invocation is, changes nothing.
before="$(readlink "$cfg/cli-plugins")"
run_helper "$home" "$cfg" >/dev/null
if [ "$(readlink "$cfg/cli-plugins")" = "$before" ] && [ ! -e "$home/.docker/cli-plugins/cli-plugins" ]; then
  ok "a second run leaves the link as it was"
else
  not_ok "a second run changed the plugin link"
fi

# 3. No user plugin directory: nothing to link, and nothing fails.
home="$sandbox/home2"; cfg="$sandbox/cfg2"
mkdir -p "$home"
if run_helper "$home" "$cfg" >/dev/null && [ ! -e "$cfg/cli-plugins" ]; then
  ok "no user plugins: no link, no error"
else
  not_ok "unexpected result without user plugins"
fi

# 4. A DOCKER_CONFIG the caller chose is respected and not modified.
home="$sandbox/home1"; own="$sandbox/own-config"
mkdir -p "$own"
exported="$(run_helper "$home" "$sandbox/unused" "$own")"
if [ "$exported" = "$own" ] && [ -z "$(ls -A "$own")" ] && [ ! -e "$sandbox/unused" ]; then
  ok "an exported DOCKER_CONFIG is kept and left untouched"
else
  not_ok "an exported DOCKER_CONFIG was overridden or modified"
fi

# 5. The symptom itself: if `docker compose` works here, it must keep working
# with the helper sourced. Skipped where Docker or Compose is not installed.
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  cfg="$sandbox/cfg-real"
  # shellcheck disable=SC2016 # expands in the child shell, as in run_helper
  if env -u DOCKER_CONFIG PPF_DOCKER_CONFIG_DIR="$cfg" \
      bash -c '. "$0" && docker compose version' "$helper" >/dev/null 2>&1; then
    ok "docker compose still runs with the helper sourced"
  else
    not_ok "docker compose stops working once the helper is sourced"
  fi
else
  echo "  skip  docker compose is not installed here"
fi

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
