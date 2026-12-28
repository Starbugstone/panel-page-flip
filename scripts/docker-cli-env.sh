#!/usr/bin/env bash
# Sourced by the local Docker helpers, never run directly:
#
#   . "$REPO_ROOT/scripts/docker-cli-env.sh"
#
# The Docker credential helper fails under WSL here ("error getting
# credentials"), so the helpers point DOCKER_CONFIG at a throwaway directory
# whose config.json names no helper. A Docker CLI looks for its plugins under
# DOCKER_CONFIG too, though, and `docker compose` installed as a user plugin in
# ~/.docker/cli-plugins then vanishes: every `docker compose` call fails with
# "unknown shorthand flag: 'd'". Linking the user's plugin directory into the
# throwaway one keeps the plugins without bringing the credential helper back.
#
# A DOCKER_CONFIG the caller already exported is respected and left untouched.
# PPF_DOCKER_CONFIG_DIR moves the throwaway directory; the tests use it.

if [ -z "${DOCKER_CONFIG:-}" ]; then
  export DOCKER_CONFIG="${PPF_DOCKER_CONFIG_DIR:-/tmp/ppf-dockercfg}"
  mkdir -p "$DOCKER_CONFIG"
  [ -f "$DOCKER_CONFIG/config.json" ] || printf '{}' > "$DOCKER_CONFIG/config.json"
  if [ -d "${HOME:-}/.docker/cli-plugins" ] && [ ! -e "$DOCKER_CONFIG/cli-plugins" ]; then
    ln -s "$HOME/.docker/cli-plugins" "$DOCKER_CONFIG/cli-plugins"
  fi
fi
