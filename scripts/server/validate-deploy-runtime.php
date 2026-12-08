<?php

// Its stdout is captured by server-deploy.sh and passed only to the backup.
// Dotenv exception messages can contain credentials from the input.
try {
    [, $appDir, $environment, $appUrl] = $argv;
    require $appDir.'/backend/vendor/autoload.php';
    (new Symfony\Component\Dotenv\Dotenv())->bootEnv($appDir.'/backend/.env', 'prod');
} catch (Throwable) {
    fwrite(STDERR, "Could not load the server's Symfony runtime configuration.\n");
    exit(1);
}

$env = $_SERVER + $_ENV;
if (($env['APP_ENV'] ?? '') !== 'prod' || ($env['APP_DEBUG'] ?? '') !== '0'
    || ($env['APP_URL'] ?? '') !== $appUrl) {
    fwrite(STDERR, "Server runtime must set APP_ENV=prod, APP_DEBUG=0 and the selected APP_URL.\n");
    exit(1);
}

if ($environment === 'staging' && (
    ($env['STAGING_ISOLATION_CONFIRMED'] ?? '') !== '1'
    || filter_var($env['ADSENSE_ENABLED'] ?? true, FILTER_VALIDATE_BOOL, FILTER_NULL_ON_FAILURE) !== false
    || filter_var($env['GOOGLE_ANALYTICS_ENABLED'] ?? true, FILTER_VALIDATE_BOOL, FILTER_NULL_ON_FAILURE) !== false
    || (!str_starts_with($env['MAILER_DSN'] ?? '', 'null://') && ($env['STAGING_MAIL_SAFETY_CONFIRMED'] ?? '') !== '1')
)) {
    fwrite(STDERR, "Staging needs reviewed isolation, safe mail, and disabled AdSense and Analytics.\n");
    exit(1);
}

$databaseUrl = $env['DATABASE_URL'] ?? '';
if (!str_starts_with($databaseUrl, 'mysql://')) {
    fwrite(STDERR, "The server runtime must set a MySQL DATABASE_URL.\n");
    exit(1);
}
echo $databaseUrl;
