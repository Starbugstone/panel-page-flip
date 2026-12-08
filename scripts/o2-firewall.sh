#!/usr/bin/env bash
# Manage only this runner's temporary O2Switch SSH exception.
set -euo pipefail

fail() { printf '[o2-firewall] %s\n' "$*" >&2; exit 1; }

validate_ipv4() {
    local octet
    local -a octets
    [[ "$1" =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] || fail 'Runner address is not IPv4.'
    IFS=. read -r -a octets <<< "$1"
    for octet in "${octets[@]}"; do
        [ "$octet" -le 255 ] || fail 'Runner address is not IPv4.'
    done
}

request() {
    local operation="$1" query="${2:-}" response
    response="$(curl --silent --fail --max-time 50 --config - \
        "https://${CPANEL_SERVER}:2083/execute/SshWhitelist/${operation}${query}" <<HEADER
header = "Authorization: cpanel ${CPANEL_USERNAME}:${CPANEL_API_TOKEN}"
HEADER
)" || { printf 'O2Switch SshWhitelist/%s request failed.\n' "$operation" >&2; return 1; }

    if ! python3 -c 'import json, sys; sys.exit(json.load(sys.stdin)["status"] != 1)' \
        <<< "$response" 2>/dev/null; then
        printf 'O2Switch SshWhitelist/%s did not return status 1.\n' "$operation" >&2
        return 1
    fi
    printf '%s' "$response"
}

for name in CPANEL_SERVER CPANEL_USERNAME CPANEL_API_TOKEN; do
    [ -n "${!name:-}" ] || fail "Required setting $name is missing."
done
[[ "$CPANEL_SERVER" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail 'Invalid CPANEL_SERVER.'
[[ "$CPANEL_USERNAME" =~ ^[A-Za-z0-9._-]+$ ]] || fail 'Invalid CPANEL_USERNAME.'
[[ "$CPANEL_API_TOKEN" =~ ^[A-Za-z0-9]+$ ]] || fail 'Invalid CPANEL_API_TOKEN format.'

case "${1:-}" in
    add)
        address="$2"
        marker="$3"
        validate_ipv4 "$address"
        [ ! -e "$marker" ] || fail 'A firewall ownership marker already exists.'
        list_response="$(request list)"
        if python3 -c '
import json
import sys
try:
    entries = json.load(sys.stdin)["data"]["list"]
    if not isinstance(entries, list):
        sys.exit(2)
    matches = [entry["address"] == sys.argv[1] and int(entry["port"]) == 22 for entry in entries]
except (ValueError, KeyError, TypeError):
    sys.exit(2)
sys.exit(0 if any(matches) else 1)
' "$address" <<< "$list_response" 2>/dev/null; then
            fail "Runner IP $address is already whitelisted."
        else
            [ "$?" -eq 1 ] || fail 'O2Switch whitelist list response has an unexpected shape.'
        fi
        printf 'Requesting a temporary SSH exception for %s.\n' "$address"
        request add "?address=$address&port=22" >/dev/null \
            || fail "Could not confirm ownership of the exception for $address. Inspect the cPanel whitelist."
        printf '%s\n' "$address" > "$marker"
        ;;
    cleanup)
        marker="$2"
        address="$(cat -- "$marker")"
        validate_ipv4 "$address"
        cleanup_failed=0
        for direction in in out; do
            request remove "?address=$address&port=22&direction=$direction" >/dev/null || cleanup_failed=1
        done
        [ "$cleanup_failed" -eq 0 ] || fail "Cleanup failed. Inspect both SSH exception directions for $address in cPanel."
        rm -f -- "$marker"
        printf 'Removed the SSH exception for %s.\n' "$address"
        ;;
    *) fail 'Usage: o2-firewall.sh add IPv4 MARKER | cleanup MARKER' ;;
esac
