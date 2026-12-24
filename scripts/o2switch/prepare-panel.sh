#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
release=${1:?Release directory required}
shared=${2:?Shared directory required}
php_bin=${3:?PHP executable required}
control_dir=$(cd "$(dirname "$0")" && pwd)
fail() { printf '%s\n' "$*" >&2; exit 1; }

[[ -f "$shared/.env.local" && ! -L "$shared/.env.local" && $(stat -c %a "$shared/.env.local") == 600 ]] ||
  fail 'Provide a real shared/.env.local with mode 600.'
[[ -d "$shared/uploads/comics" && ! -L "$shared/uploads" && ! -L "$shared/uploads/comics" ]] ||
  fail 'Create or import the target directory shared/uploads/comics before deploying.'
mkdir -p "$release/var" "$shared/quarantine" "$shared/upload-staging" "$shared/log" "$shared/page-cache"
# Share page-cache so deleting a comic removes its page images everywhere. A
# cache per release would leave copies behind in the retained older releases.
for directory in quarantine upload-staging log page-cache; do
  [[ ! -L "$shared/$directory" ]] || fail "Refusing symlinked shared $directory."
  ln -s "$shared/$directory" "$release/var/$directory"
done

# shellcheck disable=SC2016 # The quoted program is PHP.
branch=$("$php_bin" -r 'echo json_decode(file_get_contents($argv[1]), true, 32, JSON_THROW_ON_ERROR)["branch"];' "$control_dir/config.json")
case "$branch" in
  develop)
    # cPanel manages these permissions for the web server, which may run
    # as a different user from the PHP application.
    # shellcheck disable=SC2016 # The quoted program is PHP.
    password_file=$("$php_bin" -r 'echo json_decode(file_get_contents($argv[1]), true, 32, JSON_THROW_ON_ERROR)["staging_auth_file"] ?? "";' "$control_dir/config.json")
    [[ "$password_file" =~ ^/home/[a-zA-Z0-9_/-]+/\.htpasswds/[a-zA-Z0-9_./-]+$ &&
       "$password_file" != *..* && $(realpath -e "$password_file") == "$password_file" && -s "$password_file" ]] ||
      fail 'Set staging_auth_file to a real cPanel password file under ~/.htpasswds.'
    sed "s|@STAGING_PASSWORD_FILE@|$password_file|" "$control_dir/staging.htaccess.dist" >> "$release/public/.htaccess"
    printf 'User-agent: *\nDisallow: /\n' > "$release/public/robots.txt"
    ;;
  main) ;;
  *) fail 'Unknown deployment branch.' ;;
esac

# Keep assets originally shipped by retained successful releases. Inventory
# files prevent copied chunks from propagating beyond their own retention.
find "$release/public/assets" -type f -printf '%P\n' > "$release/deploy-assets.txt"
for previous in "$shared"/../releases/*; do
  [[ -f "$previous/deployment.json" && -f "$previous/deploy-assets.txt" ]] || continue
  rsync -r --ignore-existing --chmod=F644,D755 --files-from="$previous/deploy-assets.txt" \
    "$previous/public/assets/" "$release/public/assets/"
done

"$php_bin" "$control_dir/panel-runtime.php" "$release" "$shared"
ln -s "$shared/.env.local" "$release/.env.local"
cd "$release"
export APP_ENV=prod APP_DEBUG=0
"$php_bin" bin/console doctrine:migrations:migrate --no-interaction --allow-no-migration
"$php_bin" bin/console app:migrate-dropbox-tokens --no-interaction
"$php_bin" bin/console app:backfill-comic-file-size --no-interaction
"$php_bin" bin/console cache:clear --no-warmup
"$php_bin" bin/console cache:warmup
