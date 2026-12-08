#!/usr/bin/env bash
# Send this run's frontend and deployment entry point over pinned SSH.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { printf '[o2-deploy] %s\n' "$*" >&2; exit 1; }

required=(DEPLOY_ENVIRONMENT DEPLOY_BRANCH DEPLOY_SHA APP_URL PREBUILT_FRONTEND_DIR RUNNER_TEMP
    O2_REMOTE_PATH O2_BACKUP_COMMAND O2_SSH_HOST O2_SSH_USER O2_SSH_PRIVATE_KEY O2_SSH_KNOWN_HOSTS
    CPANEL_SERVER CPANEL_USERNAME CPANEL_API_TOKEN)
if [ "${DEPLOY_ENVIRONMENT:-}" = staging ]; then
    required+=(STAGING_BASIC_AUTH_USERNAME STAGING_BASIC_AUTH_PASSWORD)
fi
for name in "${required[@]}"; do
    [ -n "${!name:-}" ] || fail "Required deployment setting $name is missing. See docs/continuous-deployment.md."
done
case "$DEPLOY_ENVIRONMENT:$DEPLOY_BRANCH" in
    production:main|staging:develop) ;;
    *) fail 'Only main -> production and develop -> staging are allowed.' ;;
esac
[[ "$DEPLOY_SHA" =~ ^[0-9a-f]{40}$ ]] || fail 'DEPLOY_SHA must be a full lowercase commit SHA.'
[[ "$APP_URL" =~ ^https://[A-Za-z0-9.-]+$ ]] || fail 'APP_URL must be one HTTPS origin without a trailing slash.'
for path in "$O2_REMOTE_PATH" "$O2_BACKUP_COMMAND"; do
    [[ "$path" =~ ^(/[A-Za-z0-9._-]+)+$ && "$path/" != */../* && "$path/" != */./* ]] \
        || fail 'O2_REMOTE_PATH and O2_BACKUP_COMMAND must be absolute paths without dot components.'
done
[[ "$O2_SSH_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail 'Invalid O2_SSH_HOST.'
O2_WEB_USER="${O2_WEB_USER:-$O2_SSH_USER}"
O2_WEB_GROUP="${O2_WEB_GROUP:-$O2_WEB_USER}"
for account in "$O2_SSH_USER" "$O2_WEB_USER" "$O2_WEB_GROUP"; do
    [[ "$account" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || fail 'Invalid SSH or web account name.'
done

[[ -f "$PREBUILT_FRONTEND_DIR/index.html" && -d "$PREBUILT_FRONTEND_DIR/assets" \
    && -f "$PREBUILT_FRONTEND_DIR/robots.txt" ]] || fail 'Frontend artifact is missing index.html, assets or robots.txt.'
cmp -s "$PREBUILT_FRONTEND_DIR/deployment-commit.txt" <(printf 'commit=%s\napp_url=%s\n' "$DEPLOY_SHA" "$APP_URL") \
    || fail 'Frontend artifact does not match the deployed SHA and environment APP_URL.'
[ -z "$(find "$PREBUILT_FRONTEND_DIR" ! -type d ! -type f -print -quit)" ] \
    || fail 'Frontend artifact must contain regular files and directories only.'
file_count="$(find "$PREBUILT_FRONTEND_DIR" -type f | wc -l)"
size_kib="$(du -sk "$PREBUILT_FRONTEND_DIR" | cut -f1)"
(( file_count <= 10000 && size_kib <= 1048576 )) || fail 'Frontend artifact exceeds the file count or size limit.'

# Validate the key locally so broken settings cannot open the firewall.
ssh_dir="$(mktemp -d "$RUNNER_TEMP/o2-ssh.XXXXXXXX")"
trap 'rm -rf -- "$ssh_dir"' EXIT
umask 077
printf '%s\n' "$O2_SSH_PRIVATE_KEY" > "$ssh_dir/key"
printf '%s\n' "$O2_SSH_KNOWN_HOSTS" > "$ssh_dir/known_hosts"
unset O2_SSH_PRIVATE_KEY O2_SSH_KNOWN_HOSTS
ssh-keygen -y -P '' -f "$ssh_dir/key" >/dev/null 2>&1 || fail 'O2_SSH_PRIVATE_KEY must be an unencrypted SSH key.'
ssh-keygen -F "$O2_SSH_HOST" -f "$ssh_dir/known_hosts" >/dev/null 2>&1 \
    || fail 'O2_SSH_KNOWN_HOSTS has no entry for the SSH target.'

remote_ref="refs/heads/$DEPLOY_BRANCH"
remote_head="$(git -C "$script_dir/.." ls-remote --exit-code origin "$remote_ref")" \
    || fail 'Could not resolve the deployment branch on GitHub.'
[ "$remote_head" = "$DEPLOY_SHA"$'\t'"$remote_ref" ] \
    || fail 'This workflow SHA was superseded. Deploy the current branch head instead.'

if [ "$DEPLOY_ENVIRONMENT" = staging ]; then
    "$script_dir/o2-http-smoke.sh" preflight
fi
runner_ip="$(curl --ipv4 --silent --fail --max-time 15 https://api.ipify.org)" \
    || fail 'Could not resolve the runner IPv4 address.'
"$script_dir/o2-firewall.sh" add "$runner_ip" "$RUNNER_TEMP/o2-firewall-owned-ip"

ssh_options=(-4 -p 22 -i "$ssh_dir/key" -o BatchMode=yes -o IdentitiesOnly=yes
    -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$ssh_dir/known_hosts"
    -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=3)
# The remote shell reads its script from the command line, leaving stdin for tar.
remote_script="$(cat <<'REMOTE'
set -euo pipefail
app_dir="$1"
shift
work="$(mktemp -d "${app_dir%/*}/.panel-page-flip-deploy.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
printf "Temporary deployment directory: %s\n" "$work"
umask 022
mkdir "$work/frontend"
tar -xzf - -C "$work"
bash "$work/server-deploy.sh" "$app_dir" "$@" "$work/frontend"
REMOTE
)"
printf -v remote_command 'bash -c %q deploy %q %q %q %q %q %q %q %q' \
    "$remote_script" "$O2_REMOTE_PATH" "$DEPLOY_ENVIRONMENT" "$DEPLOY_BRANCH" "$DEPLOY_SHA" \
    "$APP_URL" "$O2_BACKUP_COMMAND" "$O2_WEB_USER" "$O2_WEB_GROUP"
# Stage the artifact under a single fixed member name so no repo path is sent.
# --transform applies to the member name only; the inputs have no links.
# shellcheck disable=SC2029 # The remote command is assembled and Bash-quoted locally.
tar --transform='s|^\./|frontend/|;s|^\.$|frontend|' -czf - \
    -C "$script_dir/server" server-deploy.sh validate-deploy-runtime.php backup-comics.sh \
    -C "$PREBUILT_FRONTEND_DIR" . \
    | ssh "${ssh_options[@]}" "$O2_SSH_USER@$O2_SSH_HOST" "$remote_command"

"$script_dir/o2-http-smoke.sh"
