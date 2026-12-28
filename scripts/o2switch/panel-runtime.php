<?php

declare(strict_types=1);

use App\Service\AppDataEncryptionService;
use Symfony\Component\Dotenv\Dotenv;

require __DIR__.'/panel-backup.php';

function validatePanelRuntime(array $env, array $config, string $shared): array
{
    if (($env['APP_ENV'] ?? '') !== 'prod' || ($env['APP_DEBUG'] ?? '') !== '0'
        || ($env['APP_URL'] ?? '') !== $config['url']) {
        throw new PanelPreparationException('Set APP_ENV=prod, APP_DEBUG=0 and the configured HTTPS APP_URL.');
    }
    foreach (['APP_ENV', 'APP_DEBUG', 'APP_URL', 'APP_SECRET', 'APP_DATA_KEY', 'DATABASE_URL', 'COMICS_DIRECTORY',
        'MAILER_DSN', 'ADSENSE_ENABLED', 'ADSENSE_CLIENT', 'GOOGLE_ANALYTICS_ENABLED', 'GOOGLE_ANALYTICS_MEASUREMENT_ID'] as $name) {
        $external = getenv($name);
        if ($external !== false && $external !== ($env[$name] ?? null)) {
            throw new PanelPreparationException('Remove environment overrides for '.$name.' from the host runtime.');
        }
    }

    $secret = $env['APP_SECRET'] ?? '';
    if (strlen($secret) < 32 || strlen(count_chars($secret, 3)) < 8
        || str_starts_with($secret, '0123456789abcdef0123456789abcdef') || panelPlaceholder($secret)) {
        throw new PanelPreparationException('Set APP_SECRET to a private random value of at least 32 characters.');
    }
    $key = $env['APP_DATA_KEY'] ?? '';
    $decodedKey = ctype_xdigit($key) && strlen($key) === 64 ? hex2bin($key) : base64_decode($key, true);
    if ($decodedKey === false || strlen(count_chars($decodedKey, 3)) < 8 || panelPlaceholder($decodedKey)
        || str_starts_with($key, '0123456789abcdef0123456789abcdef')) {
        throw new PanelPreparationException('Use the existing private APP_DATA_KEY or generate one for a new database.');
    }
    new AppDataEncryptionService($key);

    if (($env['COMICS_DIRECTORY'] ?? '') !== "$shared/uploads/comics") {
        throw new PanelPreparationException('Set COMICS_DIRECTORY to this target’s shared/uploads/comics.');
    }
    $ads = filter_var($env['ADSENSE_ENABLED'] ?? 'false', FILTER_VALIDATE_BOOL, FILTER_NULL_ON_FAILURE);
    $analytics = filter_var($env['GOOGLE_ANALYTICS_ENABLED'] ?? 'false', FILTER_VALIDATE_BOOL, FILTER_NULL_ON_FAILURE);
    if ($ads === null || ($ads && !preg_match('/^ca-pub-[0-9]{16}$/D', $env['ADSENSE_CLIENT'] ?? ''))) {
        throw new PanelPreparationException('Set ADSENSE_ENABLED explicitly and supply a valid publisher ID when enabled.');
    }
    if ($analytics === null || ($analytics && !preg_match('/^G-[A-Z0-9]{5,20}$/D', $env['GOOGLE_ANALYTICS_MEASUREMENT_ID'] ?? ''))) {
        throw new PanelPreparationException('Set GOOGLE_ANALYTICS_ENABLED explicitly and supply a valid measurement ID when enabled.');
    }
    $mailer = $env['MAILER_DSN'] ?? '';
    if ($config['branch'] === 'develop' && (
        ($env['STAGING_ISOLATION_CONFIRMED'] ?? '') !== '1' || $ads || $analytics
        || ($mailer !== 'null://null' && ($env['STAGING_MAIL_SAFETY_CONFIRMED'] ?? '') !== '1')
    )) {
        throw new PanelPreparationException('Staging requires verified isolation, safe mail, and disabled AdSense and Analytics.');
    }
    if ($mailer === '' || panelPlaceholder($mailer)) {
        throw new PanelPreparationException('Configure the target’s MAILER_DSN.');
    }
    if ($config['branch'] === 'main'
        && (!filter_var($env['MAILER_FROM_ADDRESS'] ?? '', FILTER_VALIDATE_EMAIL)
            || panelPlaceholder($env['MAILER_FROM_ADDRESS']))) {
        throw new PanelPreparationException('Set MAILER_FROM_ADDRESS to a production sender address.');
    }

    $database = parse_url($env['DATABASE_URL'] ?? '');
    if ($database === false || ($database['scheme'] ?? '') !== 'mysql') {
        throw new PanelPreparationException('Configure a MySQL DATABASE_URL for this target.');
    }
    $options = [
        'host' => $database['host'] ?? '',
        'port' => (string) ($database['port'] ?? 3306),
        'user' => rawurldecode($database['user'] ?? ''),
        'password' => rawurldecode($database['pass'] ?? ''),
    ];
    $name = rawurldecode(substr($database['path'] ?? '', 1));
    parse_str($database['query'] ?? '', $query);
    // DBAL accepts connection overrides in URI query parameters. Keep both
    // Doctrine and the dump client on the same host, credentials and database.
    if (!preg_match('/^[A-Za-z0-9_]+$/D', $name)
        || !preg_match('/^[A-Za-z0-9.-]+$/D', $options['host'])
        || $options['user'] === '' || $options['password'] === ''
        || isset($database['fragment'])
        || array_diff(array_keys($query), ['serverVersion', 'charset'])
        || panelPlaceholder($name.$options['user'].$options['password'].($database['query'] ?? ''))) {
        throw new PanelPreparationException('Configure a real DATABASE_URL using its host, credentials, database name, serverVersion and charset.');
    }
    // PDO and the MariaDB client use the local socket for localhost. An IP
    // address explicitly uses TCP.
    return [$name, $options];
}

function panelPlaceholder(string $value): bool
{
    return (bool) preg_match('/example\.(?:com|org|net|test)|do-not-use-in-prod|replace_|placeholder|change[-_]?me|cbz_password/i', $value);
}

try {
    [, $release, $shared] = $argv;
    require "$release/vendor/autoload.php";
    $config = json_decode(file_get_contents(__DIR__.'/config.json'), true, 32, JSON_THROW_ON_ERROR);
    $path = "$shared/.env.local";
    $env = (new Dotenv())->parse(file_get_contents($path), $path);
    [$database, $options] = validatePanelRuntime($env, $config, $shared);
    backupPanelData($shared, $database, $options, ($env['ALLOW_EMPTY_UPLOADS'] ?? '') === '1');
    echo "Private database and upload backup saved.\n";
} catch (PanelPreparationException $error) {
    // Only deployment messages contain text safe for the private log.
    fwrite(STDERR, $error->getMessage()."\n");
    exit(1);
} catch (Throwable) {
    fwrite(STDERR, "Cannot read private runtime configuration or prepare the backup.\n");
    exit(1);
}
