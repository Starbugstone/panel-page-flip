#!/usr/bin/env bash
set -euo pipefail
test_root=$(mktemp -d "$HOME/ppf-targets-XXXXXX")
trap 'rm -rf -- "$test_root"' EXIT
php_bin=$(command -v php)
for target in preprod production; do
  checkout="$test_root/checkout-$target"
  project_root="$test_root/$target"
  mkdir -p "$checkout/scripts"
  git init -q "$checkout"
  cp -R scripts/o2switch "$checkout/scripts/"
  bash "$checkout/scripts/o2switch/install-$target.sh" "$project_root" "$php_bin"
  # These expectations are independent of the copied installer and its example.
  # shellcheck disable=SC2016 # The quoted program is PHP.
  php -r '
    [$root, $target, $checkout] = array_slice($argv, 1);
    $config = json_decode(file_get_contents("$root/control/config.json"), true, 32, JSON_THROW_ON_ERROR);
    $staging = $target === "preprod";
    $expected = [
        "branch" => $staging ? "develop" : "main",
        "url" => $staging ? "https://dev.comics.starbugstone.com" : "https://comics.starbugstone.com",
        "workflow" => "build-frontend.yml",
        "github_repository" => "Starbugstone/panel-page-flip",
        "report_github" => false,
        "profile" => "custom",
        "health_mode" => "symfony",
        "root" => $root,
        "repository_path" => $checkout,
        "token_file" => "$root/shared/github-token",
        "custom_build_script" => "$root/control/build-panel.sh",
        "custom_prepare_script" => "$root/control/prepare-panel.sh",
    ];
    foreach ($expected as $key => $value) {
        if (($config[$key] ?? null) !== $value) throw new RuntimeException("Wrong target $target: $key");
    }
    if ($staging !== isset($config["staging_auth_file"])) throw new RuntimeException("Wrong staging authentication configuration");
    $env = file_get_contents("$root/shared/.env.local");
    if (!str_contains($env, "APP_URL=".$expected["url"]."\n")
        || !str_contains($env, "COMICS_DIRECTORY=$root/shared/uploads/comics\n")) {
        throw new RuntimeException("Wrong target environment");
    }
  ' "$project_root" "$target" "$checkout"
  [[ ! -e "$project_root/state/enabled" ]]
  [[ $(stat -c %a "$project_root/control/config.json") == 600 ]]
  [[ $(stat -c %a "$project_root/shared/.env.local") == 600 ]]
  printf 'fixture-runtime\n' > "$project_root/shared/.env.local"
  touch "$project_root/state/enabled"
  cp "$project_root/control/config.json" "$test_root/config.before"
  bash "$checkout/scripts/o2switch/install-$target.sh" "$project_root" "$php_bin"
  cmp "$test_root/config.before" "$project_root/control/config.json"
  [[ $(cat "$project_root/shared/.env.local") == fixture-runtime && -f "$project_root/state/enabled" ]]

  printf 'fixture-control\n' > "$project_root/control/build-panel.sh"
  other=production
  [[ "$target" != production ]] || other=preprod
  if bash "$checkout/scripts/o2switch/install-$other.sh" "$project_root" "$php_bin" >"$test_root/rejection.log" 2>&1; then
    printf 'Wrong-target installer unexpectedly succeeded\n' >&2
    exit 1
  fi
  grep -Fq 'does not match this target' "$test_root/rejection.log"
  cmp "$test_root/config.before" "$project_root/control/config.json"
  [[ $(cat "$project_root/control/build-panel.sh") == fixture-control ]]
  [[ $(cat "$project_root/shared/.env.local") == fixture-runtime && -f "$project_root/state/enabled" ]]
done
printf 'Target installers passed.\n'
