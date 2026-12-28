<?php

declare(strict_types=1);

final class PanelPreparationException extends RuntimeException {}

function backupPanelData(string $shared, string $database, array $options, bool $allowEmptyUploads): void
{
    $backups = "$shared/backups";
    if (is_link($backups) || (!is_dir($backups) && !mkdir($backups, 0700)) || !chmod($backups, 0700)) {
        throw new PanelPreparationException('Cannot create private backup directory.');
    }
    $snapshots = array_values(array_filter(
        glob("$backups/*", GLOB_ONLYDIR) ?: [],
        static fn (string $path): bool => !is_link($path) && (bool) preg_match('/^[0-9]{14}-[a-f0-9]{8}$/D', basename($path))
    ));
    rsort($snapshots);
    $previous = $snapshots[0] ?? null;
    if (!$allowEmptyUploads && $previous !== null && panelHasFiles("$previous/uploads") && !panelHasFiles("$shared/uploads")) {
        throw new PanelPreparationException('Shared uploads are empty but the latest backup contains files. Verify the storage before deploying.');
    }

    // Controller preparation holds the deployment lock. A timeout may leave
    // incomplete snapshots and a private client options file behind.
    foreach (glob("$backups/.partial-*", GLOB_ONLYDIR) ?: [] as $partial) {
        if (!is_link($partial) && preg_match('/^\.partial-[0-9]{14}-[a-f0-9]{8}$/D', basename($partial))) {
            panelRemoveBackup($partial);
        }
    }

    $id = gmdate('YmdHis').'-'.bin2hex(random_bytes(4));
    $work = "$backups/.partial-$id";
    if (!mkdir($work, 0700)) {
        throw new PanelPreparationException('Cannot create private backup workspace.');
    }
    try {
        $client = "[client]\n";
        foreach ($options as $name => $value) {
            $client .= $name.'="'.strtr($value, ["\\" => "\\\\", '"' => '\\"', "\n" => '\\n', "\r" => '\\r'])."\"\n";
        }
        $defaults = "$work/client.cnf";
        if (file_put_contents($defaults, $client) === false || !chmod($defaults, 0600)) {
            throw new PanelPreparationException('Cannot create private database client configuration.');
        }
        $dump = "$work/database.sql";
        $command = [
            'mariadb-dump',
            "--defaults-file=$defaults",
            '--single-transaction',
            '--quick',
            '--skip-lock-tables',
            '--no-tablespaces',
            '--hex-blob',
        ];
        // Match PDO's local connection without negotiating TLS with a
        // self-signed server certificate. Remote hosts keep client TLS checks.
        if (in_array($options['host'], ['127.0.0.1', 'localhost'], true)) {
            $command[] = '--skip-ssl';
        }
        panelBackupCommand(
            [...$command, '--', $database],
            $dump,
            'Database backup failed. Verify mariadb-dump, database permissions and disk space.'
        );
        if (filesize($dump) === 0 || !unlink($defaults)) {
            throw new PanelPreparationException('Cannot finalize private database backup.');
        }

        foreach (['uploads', 'quarantine'] as $directory) {
            $command = ['rsync', '-a'];
            if ($previous !== null && is_dir("$previous/$directory")) {
                $command[] = "--link-dest=$previous/$directory";
            }
            $command[] = "$shared/$directory/";
            $command[] = "$work/$directory";
            panelBackupCommand($command, '/dev/null', 'Comic file backup failed. Verify rsync and backup disk space.');
        }
        if (!rename($work, "$backups/$id")) {
            throw new PanelPreparationException('Cannot publish the database and comic file backup.');
        }
    } finally {
        if (is_dir($work)) {
            panelRemoveBackup($work);
        }
    }
    foreach ($snapshots as $index => $old) {
        if ($index >= 2 || filemtime($old) <= time() - 30 * 86400) {
            panelRemoveBackup($old);
        }
    }
}

function panelHasFiles(string $path): bool
{
    foreach (new RecursiveIteratorIterator(new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS)) as $entry) {
        if (!$entry->isDir()) {
            return true;
        }
    }

    return false;
}

function panelBackupCommand(array $argv, string $output, string $failure): void
{
    $process = @proc_open($argv, [
        0 => ['file', '/dev/null', 'r'],
        1 => ['file', $output, 'w'],
        2 => ['file', '/dev/null', 'w'],
    ], $pipes);
    if (!is_resource($process) || proc_close($process) !== 0) {
        throw new PanelPreparationException($failure);
    }
}

function panelRemoveBackup(string $path): void
{
    panelBackupCommand(['rm', '-rf', '--', $path], '/dev/null', 'Cannot remove a private backup workspace or expired snapshot.');
}
