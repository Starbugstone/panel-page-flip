#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
target=${1:?Deployment target required}
case "$target" in
  preprod|production) ;;
  *) printf 'Expected preprod or production.\n' >&2; exit 1 ;;
esac
root=${2:?Absolute deployment root required}
php_bin=${3:?Absolute hosting PHP binary required}
[[ "$root" =~ ^/home/[a-zA-Z0-9_/-]+$ && "$root" != *..* && "$root" != */ ]]
[[ "$php_bin" == /* && -x "$php_bin" ]]
source_dir=$(cd "$(dirname "$0")" && pwd)
checkout=$(cd "$source_dir/../.." && pwd -P)
[[ -e "$checkout/.git" ]]

# Reject an existing root belonging to another target before replacing controls.
# shellcheck disable=SC2016 # The quoted program is PHP.
"$php_bin" -r '
    $expected = json_decode(file_get_contents($argv[1]), true, 32, JSON_THROW_ON_ERROR);
    [$root, $checkout] = array_slice($argv, 2);
    $config = "$root/control/config.json";
    foreach ([$config, "$root/shared/.env.local"] as $path) {
        if (is_link($path)) throw new RuntimeException("Refusing symlinked private configuration.");
    }
    if (!file_exists($config)) exit(0);
    $actual = json_decode(file_get_contents($config), true, 32, JSON_THROW_ON_ERROR);
    $identity = ["root" => $root, "repository_path" => $checkout] + array_intersect_key(
        $expected, array_flip(["github_repository", "branch", "workflow", "url"])
    );
    foreach ($identity as $key => $value) {
        if (($actual[$key] ?? null) !== $value) throw new RuntimeException("Existing $key does not match this target; use its own root and checkout.");
    }
' "$source_dir/$target.config.example.json" "$root" "$checkout"

fresh_config=false
fresh_env=false
[[ -e "$root/control/config.json" ]] || fresh_config=true
[[ -e "$root/shared/.env.local" ]] || fresh_env=true
bash "$source_dir/install.sh" "$root"
for hook in build-panel.sh prepare-panel.sh panel-runtime.php panel-backup.php staging.htaccess.dist; do
  install -m 700 "$source_dir/$hook" "$root/control/$hook.next"
  mv "$root/control/$hook.next" "$root/control/$hook"
done
if "$fresh_config"; then
  # shellcheck disable=SC2016 # The quoted program is PHP.
  "$php_bin" -r '
    $config = json_decode(file_get_contents($argv[1]), true, 32, JSON_THROW_ON_ERROR);
    [$root, $checkout, $php] = array_slice($argv, 2);
    $config = array_replace($config, [
        "root" => $root,
        "repository_path" => $checkout,
        "php_bin" => $php,
        "token_file" => "$root/shared/github-token",
        "custom_build_script" => "$root/control/build-panel.sh",
        "custom_prepare_script" => "$root/control/prepare-panel.sh",
    ]);
    if (isset($config["staging_auth_file"])) {
        $config["staging_auth_file"] = str_replace("/home/CPANEL_USER/", "/home/".explode("/", $root)[2]."/", $config["staging_auth_file"]);
    }
    file_put_contents("$root/control/config.json.next", json_encode($config, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR)."\n");
    rename("$root/control/config.json.next", "$root/control/config.json");
  ' "$source_dir/$target.config.example.json" "$root" "$checkout" "$php_bin"
fi
if "$fresh_env"; then
  sed "s@^COMICS_DIRECTORY=.*@COMICS_DIRECTORY=$root/shared/uploads/comics@" \
    "$source_dir/$target.env.example" > "$root/shared/.env.local"
fi
chmod 600 "$root/control/config.json" "$root/shared/.env.local"
printf '%s controls installed. Complete the private configuration and create or import shared storage before deploying.\n' "$target"
