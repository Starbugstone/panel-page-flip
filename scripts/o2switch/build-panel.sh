#!/usr/bin/env bash
set +x
set -euo pipefail
umask 027
source_dir=${1:?Source archive required}
release_dir=${2:?New release directory required}
php_bin=${3:?PHP executable required}
composer_bin=${4:?Composer PHP executable required}
control_dir=$(cd "$(dirname "$0")" && pwd)
[[ -d "$source_dir/backend" && -d "$source_dir/frontend" && ! -e "$release_dir" ]]
# The controller already validates the configured HTTPS origin. Give Vite the
# same origin as Symfony for canonical URLs, robots, and the sitemap.
# shellcheck disable=SC2016 # The quoted program is PHP.
app_url=$("$php_bin" -r 'echo json_decode(file_get_contents($argv[1]), true, 32, JSON_THROW_ON_ERROR)["url"];' "$control_dir/config.json")
"$php_bin" "$composer_bin" install --working-dir="$source_dir/backend" \
  --no-dev --prefer-dist --no-interaction --no-scripts --no-plugins --optimize-autoloader
# Symfony Runtime normally generates this bridge from a Composer plugin.
# shellcheck disable=SC2016 # The quoted program is PHP.
"$php_bin" -r '
    $vendor = $argv[1]."/backend/vendor";
    $template = file_get_contents($vendor."/symfony/runtime/Internal/autoload_runtime.template");
    $code = strtr($template, [
        "%project_dir%" => "dirname(__DIR__)",
        "%runtime_class%" => var_export("Symfony\\Component\\Runtime\\SymfonyRuntime", true),
        "%runtime_options%" => "[\"project_dir\" => dirname(__DIR__)]",
    ]);
    if (file_put_contents($vendor."/autoload_runtime.php", $code) === false) exit(1);
' "$source_dir"
npm --prefix "$source_dir/frontend" ci --include=dev --ignore-scripts --cache "$source_dir/npm-cache"
APP_URL="$app_url" npm --prefix "$source_dir/frontend" run build
cp -R "$source_dir/frontend/dist/." "$source_dir/backend/public/"
mv "$source_dir/backend" "$release_dir"
