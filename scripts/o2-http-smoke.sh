#!/usr/bin/env bash
set -euo pipefail

fail() { printf '[o2-smoke] %s\n' "$*" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
curl_options=(--silent --proto '=https' --connect-timeout 10 --max-time 30 --write-out '%{http_code}')

fetch() {
    local expected="$1" path="$2" status
    shift 2
    status="$(curl "${curl_options[@]}" "$@" --output "$work/body" --dump-header "$work/headers" "$APP_URL$path")" \
        || fail "Request failed for $path."
    [ "$status" = "$expected" ] || fail "$path returned HTTP $status, expected $expected."
}

asset_from_index() { sed -nE 's#.*src="(/assets/[A-Za-z0-9._-]+\.js)".*#\1#p' "$1" | sort -u; }
auth=()
if [ "$DEPLOY_ENVIRONMENT" = staging ]; then
    fetch 401 /
    fetch 401 /api/config
    fetch 401 /api/public-config
    auth=(--user "$STAGING_BASIC_AUTH_USERNAME:$STAGING_BASIC_AUTH_PASSWORD")
fi

fetch 200 / "${auth[@]}"
asset_path="$(asset_from_index "$work/body")"
[[ "$asset_path" =~ ^/assets/[A-Za-z0-9._-]+\.js$ ]] || fail 'Frontend response has no unique JavaScript entry point.'
if [ "$DEPLOY_ENVIRONMENT" = staging ]; then
    grep -qiE '^x-robots-tag:[[:space:]]*noindex([,[:space:]]|$)' "$work/headers" \
        || fail 'Staging frontend response must send X-Robots-Tag: noindex.'
    fetch 401 "$asset_path"
    fetch 200 /robots.txt "${auth[@]}"
    grep -qxF 'Disallow: /' "$work/body" || fail 'Staging robots.txt must disallow all paths.'
fi
if [ "${1:-}" != preflight ]; then
    [ "$asset_path" = "$(asset_from_index "$PREBUILT_FRONTEND_DIR/index.html")" ] \
        || fail 'Live JavaScript entry point does not match the deployed artifact.'
fi
fetch 200 "$asset_path" "${auth[@]}"
grep -qiE '^content-type:[[:space:]]*(application|text)/javascript([;[:space:]]|$)' "$work/headers" \
    || fail 'The frontend entry point did not return JavaScript.'
fetch 200 /api/public-config "${auth[@]}"
grep -qiE '^content-type:[[:space:]]*application/json([;[:space:]]|$)' "$work/headers" \
    || fail 'The public API did not return JSON.'
printf '[o2-smoke] %s frontend, asset and public API checks passed.\n' "$DEPLOY_ENVIRONMENT"
