<?php

declare(strict_types=1);

// Proves that directories hold the same files:
// compare-trees.php CACHE [--snapshot=]DIRECTORY [--snapshot=]DIRECTORY...
//
// Every file is hashed once. CACHE remembers the hash with the file's name, inode, size, mtime
// and ctime, and a file is read again if any of them changed. Writing to a file always changes
// its ctime, so a slow first run makes later runs quick without trusting names or sizes.
//
// Making the next snapshot adds a hard link, which also changes ctime. --snapshot ignores ctime,
// so use it only for the deployer's private snapshots: nothing rewrites those.
//
// The directories must not change meanwhile. Damage below the filesystem is only found with a
// new CACHE. An interrupted run continues where it stopped.

if ($argc < 4) {
    fwrite(STDERR, "Usage: compare-trees.php CACHE [--snapshot=]DIRECTORY [--snapshot=]DIRECTORY...\n");
    exit(2);
}
umask(077);
[$cachePath, $directories] = [$argv[1], array_slice($argv, 2)];

$known = [];
foreach (is_file($cachePath) ? file($cachePath, FILE_IGNORE_NEW_LINES) : [] as $line) {
    if (preg_match('/^([a-f0-9]{40}(?::\d+){4}) (\d+) ([a-f0-9]{64})$/D', $line, $match)) {
        $known[$match[1]] = [$match[2], $match[3]];
    }
}
$cache = fopen($cachePath, 'a');
$bytes = $filesRead = 0;
$started = microtime(true);

$identify = static function (string $path, string $name): array {
    clearstatcache(true, $path);
    $stat = @lstat($path) ?: throw new RuntimeException('A file disappeared while it was being checked.');

    return [implode(':', [sha1($name), $stat['dev'], $stat['ino'], $stat['size'], $stat['mtime']]), (string) $stat['ctime'], $stat];
};

try {
    if ($cache === false) {
        throw new RuntimeException('Cannot write the cache.');
    }
    $trees = [];
    foreach ($directories as $directory) {
        $snapshot = str_starts_with($directory, '--snapshot=');
        $directory = rtrim($snapshot ? substr($directory, 11) : $directory, '/');
        if (!is_dir($directory) || is_link($directory)) {
            throw new RuntimeException('Every argument after the cache must be a real directory.');
        }
        $tree = [];
        $files = new RecursiveIteratorIterator(new RecursiveDirectoryIterator($directory, FilesystemIterator::SKIP_DOTS));
        foreach ($files as $path => $file) {
            // A symlink can lead to other content from another place, so equal links prove nothing.
            if ($file->isLink() || !$file->isFile() || !$file->isReadable()) {
                throw new RuntimeException('A symlink, special or unreadable file is in the way.');
            }
            $name = substr($path, strlen($directory) + 1);
            [$key, $ctime, $stat] = $identify($path, $name);
            [$knownCtime, $hash] = $known[$key] ?? [null, null];
            if ($hash === null || (!$snapshot && $knownCtime !== $ctime)) {
                $now = time();
                $hash = @hash_file('sha256', $path);
                if ($hash === false || array_slice($identify($path, $name), 0, 2) !== [$key, $ctime]) {
                    throw new RuntimeException('A file is unreadable or changed while it was being read. Run this again.');
                }
                $bytes += $stat['size'];
                ++$filesRead;
                // Timestamps are in seconds: a file this recent could still change unnoticed.
                if (max($stat['mtime'], $stat['ctime']) < $now - 1) {
                    $known[$key] = [$ctime, $hash];
                    if (fwrite($cache, "$key $ctime $hash\n") === false) {
                        throw new RuntimeException('Cannot write the cache.');
                    }
                }
            }
            $tree[$name] = $hash;
        }
        if ($tree === []) {
            throw new RuntimeException('A directory holds no files.');
        }
        $trees[] = $tree;
    }
} catch (Throwable $error) {
    fwrite(STDERR, 'STOP: '.$error->getMessage()."\n");
    exit(1);
}

$seconds = microtime(true) - $started;
printf("%d file(s), %.1f GiB read in %d s (%.0f MiB/s)\n", $filesRead, $bytes / 2 ** 30, $seconds, $bytes / 2 ** 20 / max($seconds, 0.001));

$different = [];
foreach (array_slice($trees, 1) as $tree) {
    foreach ($trees[0] + $tree as $name => $ignored) {
        if (($trees[0][$name] ?? null) !== ($tree[$name] ?? null)) {
            $different[$name] = true;
        }
    }
}
if ($different !== []) {
    // File names are private: keep them out of the terminal and its logs.
    file_put_contents("$cachePath.different", implode("\n", array_keys($different))."\n");
    printf("STOP: %d file(s) differ, listed in %s.different\n", count($different), $cachePath);
    exit(1);
}
printf("files verified: %d identical in %d directories\n", count($trees[0]), count($trees));
