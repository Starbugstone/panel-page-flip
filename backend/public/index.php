<?php

use App\Kernel;

// O2Switch serves releases through a `current` symlink. PHP can keep running the
// previous release's cached copy of this file after the switch, for as long as its
// process lives (opcache.revalidate_path=0), so hand over to the release that
// `current` names. PHP never caches readlink().
// Symfony Runtime includes this file a second time. The release is chosen once and
// SCRIPT_FILENAME names its real path, so a switch in between cannot mix two releases.
$releases = dirname(__DIR__, 2);
if (basename($releases) === 'releases' && !defined('APP_RELEASE_CHOSEN')) {
    define('APP_RELEASE_CHOSEN', true);
    $_SERVER['SCRIPT_FILENAME'] = __FILE__;
    $current = @readlink(dirname($releases).'/current');
    if ($current && $current !== dirname(__DIR__) && dirname($current) === $releases && is_file($current.'/public/index.php')) {
        return require $_SERVER['SCRIPT_FILENAME'] = $current.'/public/index.php';
    }
}

require_once dirname(__DIR__).'/vendor/autoload_runtime.php';

return function (array $context) {
    return new Kernel($context['APP_ENV'], (bool) $context['APP_DEBUG']);
};
