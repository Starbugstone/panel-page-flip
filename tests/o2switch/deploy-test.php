<?php
/** No hosting/network access. Exercise state transitions with fake build/health boundaries. */
declare(strict_types=1);
require __DIR__ . '/../../scripts/o2switch/deploy.php';

function verify(bool $condition, string $message): void
{
    if (!$condition) {
        throw new RuntimeException($message);
    }
}
class FixtureDeployer extends HostingDeployer
{
    public string $sha;
    public bool $ci = true;
    public bool $failBuild = false;
    public bool $health = true;
    public bool $stale = false;
    public int $builds = 0;
    public array $healthCalls = [];
    protected function preflight(): void {}
    protected function head(): string
    {
        return $this->sha;
    }
    protected function approved(string $sha): bool
    {
        return $this->ci;
    }
    protected function build(string $sha, string $id): void
    {
        ++$this->builds;
        if ($this->failBuild) {
            throw new RuntimeException('Simulated build failure');
        }
        mkdir($this->config['root'] . "/releases/$id", 0700);
        if ($this->stale) {
            $this->sha = str_repeat('f', 40);
        }
    }
    protected function prepare(string $id): void {}
    protected function healthy(string $id, ?string $previous = null): bool
    {
        $this->healthCalls[] = [$id, $previous];
        return $this->health;
    }
}
/** Keeps the real build() and prune(). Its sites need no migrations or shared settings. */
class BuildFixtureDeployer extends HostingDeployer
{
    public string $sha;
    protected function preflight(): void {}
    protected function head(): string
    {
        return $this->sha;
    }
    protected function approved(string $sha): bool
    {
        return true;
    }
    protected function prepare(string $id): void {}
    protected function healthy(string $id, ?string $previous = null): bool
    {
        return true;
    }
}
class GitFixtureDeployer extends HostingDeployer
{
    public function fetch(): string
    {
        return $this->head();
    }
    public function execute(array $command): string
    {
        return $this->run($command, true);
    }
}
$root = sys_get_temp_dir() . '/hosting-test-' . bin2hex(random_bytes(6));
mkdir($root);
$config = [
    'root' => $root,
    'repository_path' => $root,
    'github_repository' => 'owner/repo',
    'branch' => 'main',
    'workflow' => 'ci.yml',
    'token_file' => "$root/token",
    'php_bin' => PHP_BINARY,
    'composer_bin' => '/usr/bin/composer',
    'node_bin_dir' => '/usr/bin',
    'url' => 'https://demo.example.com',
    'keep_releases' => 3,
];
$readState = fn() => HostingDeployer::readJson("$root/state/state.json");
$current = fn() => readlink("$root/current");
try {
    $deployer = new FixtureDeployer($config);
    $deployer->sha = str_repeat('a', 40);
    $deployer->command('poll');
    verify($deployer->builds === 0, 'Default must be disabled');
    $deployer->command('enable');
    $deployer->ci = false;
    $deployer->command('poll');
    verify($deployer->builds === 0, 'Failed CI must block build');
    $deployer->ci = true;
    $deployer->command('poll');
    $first = $current();
    verify(
        $deployer->healthCalls[0] === [basename($first), null],
        'The first deployment must have no previous release',
    );
    $deployer->command('poll');
    verify($deployer->builds === 1, 'Repeated poll must be idempotent');
    $deployer->sha = str_repeat('b', 40);
    $deployer->failBuild = true;
    try {
        $deployer->command('poll');
    } catch (RuntimeException) {
    }
    verify(
        $current() === $first && $readState()['attempt']['status'] === 'failed',
        'Build failure must preserve current',
    );
    $deployer->command('poll');
    verify($deployer->builds === 2, 'Failed commit must not automatically retry');
    $deployer->failBuild = false;
    $deployer->command('retry');
    $second = $current();
    verify($second !== $first, 'Explicit retry must build same commit');
    verify(
        end($deployer->healthCalls) === [basename($second), basename($first)],
        'Health grace must identify the release active before the switch',
    );
    $deployer->sha = str_repeat('c', 40);
    $deployer->health = false;
    try {
        $deployer->command('poll');
    } catch (RuntimeException) {
    }
    verify($current() === $second, 'Bad health must restore prior code');
    $deployer->health = true;
    $deployer->stale = true;
    $deployer->sha = str_repeat('d', 40);
    try {
        $deployer->command('poll');
    } catch (RuntimeException) {
    }
    verify($current() === $second, 'New main commit during build must prevent activation');
    $deployer->stale = false;
    foreach (['1', '2', '3', '4'] as $char) {
        $deployer->sha = str_repeat($char, 40);
        $deployer->command('poll');
    }
    $releases = $readState()['successful'];
    verify(
        count($releases) === 3 && count(glob("$root/releases/*")) === 3,
        'Retention must keep exactly three successful builds',
    );
    $beforeRollback = basename($current());
    $deployer->command('rollback', $releases[1]);
    verify(
        end($deployer->healthCalls) === [$releases[1], $beforeRollback],
        'Rollback grace must identify the source release, not the rollback target',
    );
    verify(
        basename($current()) === $releases[1] && !is_file("$root/state/enabled"),
        'Rollback must pause automatic deploys',
    );
    $lock = fopen("$root/deploy.lock", 'c');
    flock($lock, LOCK_EX);
    $before = $deployer->builds;
    $blocked = new FixtureDeployer($config);
    $blocked->sha = str_repeat('e', 40);
    $refused = null;
    try {
        $blocked->command('deploy');
    } catch (RuntimeException $e) {
        $refused = $e->getMessage();
    }
    verify(
        $blocked->builds === 0 && $deployer->builds === $before,
        'Lock must prevent concurrent deployment',
    );
    verify(
        $refused !== null && str_contains($refused, 'deploy did nothing'),
        'A deploy skipped under the lock must fail and say it did nothing',
    );
    // The real CLI: an operator command skipped under the lock exits nonzero, so a
    // runbook step cannot pass while polling stays on; an overlapping cron poll exits 0.
    file_put_contents("$root/state/enabled", "enabled\n");
    $cli = "$root/config.json";
    file_put_contents($cli, json_encode($config, JSON_THROW_ON_ERROR));
    chmod($cli, 0600);
    $run = function (string $command) use ($cli): array {
        $process = proc_open(
            [PHP_BINARY, __DIR__ . '/../../scripts/o2switch/deploy.php', $cli, $command],
            [1 => ['pipe', 'w'], 2 => ['pipe', 'w']],
            $pipes,
        );
        $output = stream_get_contents($pipes[1]) . stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        return [proc_close($process), $output];
    };
    foreach (['disable', 'enable', 'retry', 'rollback', 'deploy', 'status'] as $command) {
        [$exit, $output] = $run($command);
        verify(
            $exit !== 0 && str_contains($output, "$command did nothing"),
            "A $command skipped under the lock must exit nonzero: $exit $output",
        );
    }
    verify(is_file("$root/state/enabled"), 'A skipped disable must leave polling on');
    [$exit, $output] = $run('poll');
    verify($exit === 0, "An overlapping poll must exit 0: $exit $output");
    flock($lock, LOCK_UN);
    fclose($lock);
    [$exit, $output] = $run('disable');
    // The child process removed the file; drop PHP's cached stat from the earlier is_file().
    clearstatcache();
    verify(
        $exit === 0 && !is_file("$root/state/enabled"),
        "An uncontended disable must remove state/enabled: $exit $output",
    );
    unlink($cli);
    $good = [
        'head_sha' => str_repeat('a', 40),
        'head_branch' => 'main',
        'event' => 'push',
        'status' => 'completed',
        'conclusion' => 'success',
        'head_repository' => ['full_name' => 'owner/repo'],
    ];
    verify(HostingDeployer::eligible($good, $config, $good['head_sha']), 'Trusted run must pass');
    foreach (
        [
            'event' => 'pull_request',
            'status' => 'in_progress',
            'conclusion' => 'failure',
            'head_sha' => str_repeat('b', 40),
            'head_branch' => 'other',
            'head_repository' => ['full_name' => 'fork/repo'],
        ]
        as $key => $value
    ) {
        verify(
            !HostingDeployer::eligible(
                array_replace($good, [$key => $value]),
                $config,
                $good['head_sha'],
            ),
            "Must reject $key mismatch",
        );
    }
    $outside = "$root/outside";
    mkdir($outside);
    file_put_contents("$outside/keep", 'safe');
    $tree = "$root/tree";
    mkdir($tree);
    symlink($outside, "$tree/link");
    HostingDeployer::removeTree($tree);
    verify(is_file("$outside/keep"), 'Cleanup must not follow symlinks');

    // Exercise real Git fetch through a local SSH stand-in, with no network access.
    // This catches the deployer dropping a repository's explicitly selected key.
    $bin = "$root/bin";
    mkdir($bin);
    symlink(PHP_BINARY, "$bin/php");
    $origin = "$root/origin";
    $checkout = "$root/checkout";
    mkdir($checkout);
    $identity = "$root/project-key";
    file_put_contents($identity, 'test fixture, not an SSH key');
    chmod($identity, 0600);
    file_put_contents(
        "$bin/ssh",
        "#!/bin/sh\nprintf '%s\\n' \"\$@\" > " .
            escapeshellarg("$root/ssh-args") .
            "\nexec git upload-pack " .
            escapeshellarg($origin) .
            "\n",
    );
    chmod("$bin/ssh", 0700);
    $gitConfig = array_replace($config, [
        'repository_path' => $checkout,
        'php_bin' => "$bin/php",
        'node_bin_dir' => $bin,
        'ssh_key' => $identity,
    ]);
    $gitDeployer = new GitFixtureDeployer($gitConfig);
    $gitDeployer->execute(['git', 'init', '--initial-branch=main', $origin]);
    $gitDeployer->execute([
        'git',
        '-C',
        $origin,
        '-c',
        'user.name=Fixture',
        '-c',
        'user.email=fixture@example.com',
        'commit',
        '--allow-empty',
        '-m',
        'Fixture',
    ]);
    $expectedSha = trim($gitDeployer->execute(['git', '-C', $origin, 'rev-parse', 'HEAD']));
    $gitDeployer->execute(['git', 'init', $checkout]);
    $gitDeployer->execute([
        'git',
        '-C',
        $checkout,
        'remote',
        'add',
        'origin',
        'ssh://git@github.com/owner/repo.git',
    ]);
    // A per-repository SSH command must not defeat the deployer's strict flags/key.
    $gitDeployer->execute(['git', '-C', $checkout, 'config', 'core.sshCommand', 'false']);
    verify(
        $gitDeployer->fetch() === $expectedSha,
        'Fetch with a dedicated key must retrieve the expected commit',
    );
    $sshArguments = file("$root/ssh-args", FILE_IGNORE_NEW_LINES);
    foreach (
        ['BatchMode=yes', 'StrictHostKeyChecking=yes', 'IdentitiesOnly=yes', '-i', $identity]
        as $argument
    ) {
        verify(in_array($argument, $sshArguments, true), "SSH fetch must use $argument");
    }
    foreach (['relative-key', '/tmp/../key', '/tmp/key;echo'] as $invalidKey) {
        $rejected = false;
        try {
            new GitFixtureDeployer(array_replace($gitConfig, ['ssh_key' => $invalidKey]));
        } catch (RuntimeException) {
            $rejected = true;
        }
        verify($rejected, 'Invalid SSH key paths must be rejected');
    }
    $defaultDeployer = new GitFixtureDeployer(array_replace($gitConfig, ['ssh_key' => '']));
    verify(
        $defaultDeployer->fetch() === $expectedSha,
        'Default SSH identity behavior must still work',
    );
    verify(
        !in_array('-i', file("$root/ssh-args", FILE_IGNORE_NEW_LINES), true),
        'Empty ssh_key must leave identity selection to SSH',
    );

    // Run the real build on real commits. A link in public/ must not send a write outside the release.
    $site = "$root/site";
    $git = fn(string ...$arguments) => trim(
        $gitDeployer->execute([
            'git',
            '-C',
            $site,
            '-c',
            'user.name=Fixture',
            '-c',
            'user.email=fixture@example.com',
            ...$arguments,
        ]),
    );
    $gitDeployer->execute(['git', 'init', '--initial-branch=main', $site]);
    $commit = function (array $files, array $links = []) use ($site, $git): string {
        HostingDeployer::removeTree("$site/public");
        mkdir("$site/public/assets", 0755, true);
        foreach ($files as $path => $text) {
            file_put_contents("$site/public/$path", $text);
        }
        foreach ($links as $path => $to) {
            symlink($to, "$site/public/$path");
        }
        $git('add', '-A');
        $git('commit', '-m', 'Fixture');
        return $git('rev-parse', 'HEAD');
    };
    $page = ['index.html' => '<html>', 'assets/game.js' => 'game'];
    // Stand-ins that write where the real ones do. A site can ask them to leave a link:
    // link-package for a Composer package elsewhere in the commit, link-output for the build's own folder,
    // and link-after ("path target") for any other link that the build makes.
    file_put_contents(
        "$bin/composer",
        <<<'PHP'
        <?php
        foreach ($argv as $argument) if (str_starts_with($argument, '--working-dir=')) chdir(substr($argument, 14));
        mkdir('vendor/bin', 0755, true);
        mkdir('vendor/symfony/runtime/Internal', 0755, true);
        touch('vendor/symfony/runtime/Internal/autoload_runtime.template');
        mkdir('vendor/acme');
        file_put_contents('vendor/acme/tool', 'tool');
        symlink('../acme/tool', 'vendor/bin/tool');
        if (is_file('link-package')) symlink(file_get_contents('link-package'), 'vendor/acme/package');
        PHP
        ,
    );
    file_put_contents(
        "$bin/npm",
        <<<'SH'
        #!/bin/sh
        if [ "$1" = --prefix ]; then cd "$2" || exit 1; shift 2; fi
        if [ "$1" != run ]; then touch packages-installed
        elif [ -f link-output ]; then ln -s "$(cat link-output)" dist
        else
          cp -R public dist
          if [ -f link-after ]; then read -r path target < link-after; ln -s "$target" "$path"; fi
        fi
        SH
        ,
    );
    chmod("$bin/npm", 0700);
    putenv("PATH=$bin:" . getenv('PATH')); // PHP finds npm through its own PATH, not the one it gives the command.
    foreach (['custom', 'vite-static'] as $profile) {
        $base = "$root/$profile";
        mkdir("$base/control", 0700, true);
        // A custom build step that copies public/ into the new, empty release and keeps links as links.
        file_put_contents(
            "$base/control/build.sh",
            "mkdir -p \"\$2\"\ncp -RP \"\$1/public\" \"\$2/public\"\n",
        );
        $builder = new BuildFixtureDeployer(
            array_replace($config, [
                'root' => $base,
                'repository_path' => $site,
                'php_bin' => "$bin/php",
                'node_bin_dir' => $bin,
                'frontend_dir' => '.',
                'profile' => $profile,
                'custom_build_script' => $profile === 'custom' ? "$base/control/build.sh" : '',
                'health_mode' => 'static',
            ]),
        );
        $builder->sha = $commit($page + ['release.txt' => 'not the host\'s own marker']);
        $builder->command('deploy');
        $live = readlink("$base/current");
        verify(
            file_get_contents("$live/public/release.txt") === basename($live) . "\n",
            'The host must write its own release marker',
        );
        verify(
            file_get_contents("$live/public/assets/game.js") === 'game',
            'The real build must publish the files',
        );
        verify(
            (fileperms($live) & 0777) === 0755 &&
                (fileperms("$live/public/assets") & 0777) === 0755 &&
                (fileperms("$live/public/index.html") & 0777) === 0644,
            'Public files must be readable and not writable',
        );
        $secret = "$base/shared/secret";
        file_put_contents($secret, 'private');
        chmod($secret, 0600);
        foreach (
            [
                'release.txt' => $secret,
                '.htaccess' => "$base/shared/created",
                'assets/secret.txt' => $secret,
                'shared' => "$base/shared",
                'copy.js' => 'assets/game.js',
            ]
            as $path => $to
        ) {
            $builder->sha = $commit($page, [$path => $to]);
            $reason = '';
            try {
                $builder->command('deploy');
            } catch (RuntimeException $e) {
                $reason = $e->getMessage();
            }
            verify(
                file_get_contents($secret) === 'private' && (fileperms($secret) & 0777) === 0600,
                "$profile: a link at $path must not change a file outside the release",
            );
            verify(
                !file_exists("$base/shared/created"),
                "$profile: a link at $path must not create a file outside the release",
            );
            $expected = match (true) {
                $path === 'copy.js'
                    => 'Public output must not contain symlinks.', // It stays inside the commit.
                $path === '.htaccess' => 'This link leads to nothing: public/.htaccess',
                default => "This link leads outside the build: public/$path",
            };
            verify(
                $reason === $expected,
                "$profile: a link at $path must be refused, got: $reason",
            );
            verify(
                readlink("$base/current") === $live && count(glob("$base/releases/*")) === 1,
                "$profile: a refused link must leave the live release alone",
            );
        }
        // The public folder, or the static profile's output folder, can itself arrive as a link.
        mkdir("$base/shared/public");
        file_put_contents("$base/shared/public/index.html", '<html>');
        HostingDeployer::removeTree("$site/public");
        symlink("$base/shared/public", "$site/public");
        $git('add', '-A');
        $git('commit', '-m', 'Fixture');
        $builder->sha = $git('rev-parse', 'HEAD');
        $refused = false;
        try {
            $builder->command('deploy');
        } catch (RuntimeException) {
            $refused = true;
        }
        verify(
            $refused && readlink("$base/current") === $live,
            "$profile: a linked public folder must be refused",
        );
        verify(
            scandir("$base/shared/public") === ['.', '..', 'index.html'],
            "$profile: a linked public folder must not be written to",
        );

        // Old release logs go. The poller's and controller's own logs stay, whatever their age.
        array_map('unlink', glob("$base/logs/*.log"));
        foreach (['cron.log', 'control.log', 'notes.log'] as $name) {
            file_put_contents("$base/logs/$name", $name);
            touch("$base/logs/$name", 1);
        }
        for ($i = 10; $i < 35; ++$i) {
            $name =
                "$base/logs/" .
                str_repeat('a', 40) .
                "-202601010000$i-" .
                str_repeat('0', 8) .
                '.log';
            file_put_contents($name, 'old');
            touch($name, 1000 + $i);
        }
        $builder->sha = $commit($page + ['assets/new.js' => 'new']);
        $builder->command('deploy');
        foreach (['cron.log', 'control.log', 'notes.log'] as $name) {
            verify(is_file("$base/logs/$name"), "$profile: pruning must keep $name");
        }
        $kept = glob("$base/logs/" . str_repeat('[a-f0-9]', 40) . '-*.log');
        verify(
            count($kept) === 20,
            "$profile: pruning must keep the 20 newest release logs, kept " . count($kept),
        );
        verify(
            is_file("$base/logs/" . basename(readlink("$base/current")) . '.log') &&
                !is_file("$base/logs/" . str_repeat('a', 40) . '-20260101000010-00000000.log'),
            "$profile: pruning must remove the oldest release logs",
        );
    }

    // The folders of a larger site, any of which can arrive as a link, or be left as one by the build.
    $outside = "$root/outside";
    foreach (
        ['web/frontend/public', 'frontend/public', 'frontend/dist', 'backend/public', 'dist']
        as $folder
    ) {
        mkdir("$outside/$folder", 0755, true);
        file_put_contents("$outside/$folder/index.html", '<html>outside');
    }
    $listing = fn(): string => $gitDeployer->execute([
        'find',
        $outside,
        '-printf',
        '%p %m %s %T@\n',
    ]);
    $before = $listing();
    $nested = "$root/nested";
    mkdir($nested);
    foreach (['vite-static', 'symfony-vite'] as $profile) {
        $base = "$root/nested-$profile";
        mkdir($base, 0700);
        $builder = new BuildFixtureDeployer(
            array_replace($config, [
                'root' => $base,
                'repository_path' => $nested,
                'php_bin' => "$bin/php",
                'composer_bin' => "$bin/composer",
                'node_bin_dir' => $bin,
                'frontend_dir' => 'web/frontend',
                'backend_dir' => 'api/backend',
                'profile' => $profile,
                'health_mode' => $profile === 'vite-static' ? 'static' : 'symfony',
            ]),
        );
        $build = function (array $links, array $files = []) use (
            $gitDeployer,
            $nested,
            &$builder,
        ): string {
            HostingDeployer::removeTree($nested);
            foreach (
                [
                    'web/frontend/public',
                    'api/backend/public',
                    'other/frontend/public',
                    'shared',
                    'frontend/public',
                    'backend/public',
                ]
                as $folder
            ) {
                mkdir("$nested/$folder", 0755, true);
            }
            foreach (
                $files + [
                    'web/frontend/public/index.html' => '<html>',
                    'api/backend/public/index.php' => '<?php',
                    'other/frontend/public/index.html' => '<html>',
                    'shared/notes' => 'notes',
                    'frontend/public/index.html' => '<html>',
                    'backend/public/index.php' => '<?php',
                ]
                as $path => $text
            ) {
                file_put_contents("$nested/$path", $text);
            }
            foreach ($links as $path => $to) {
                HostingDeployer::removeTree("$nested/$path");
                symlink($to, "$nested/$path");
            }
            $git = [
                'git',
                '-C',
                $nested,
                '-c',
                'user.name=Fixture',
                '-c',
                'user.email=fixture@example.com',
            ];
            foreach (
                [['init', '--initial-branch=main'], ['add', '-A'], ['commit', '-m', 'Fixture']]
                as $arguments
            ) {
                $gitDeployer->execute([...$git, ...$arguments]);
            }
            $builder->sha = trim($gitDeployer->execute([...$git, 'rev-parse', 'HEAD']));
            try {
                $builder->command('deploy');
            } catch (RuntimeException $e) {
                return $e->getMessage();
            }
            return '';
        };
        // Links that stay inside the commit, away from the folders below, are harmless. So is one to its top folder.
        $reason = $build([
            'README.md' => 'web/frontend/public/index.html',
            'top' => '.',
            'api/backend/self' => '.',
        ]);
        verify(
            $reason === '' && file_get_contents("$base/current/public/index.html") === '<html>',
            "$profile: an ordinary nested site must deploy, got: $reason",
        );
        $live = readlink("$base/current");
        if ($profile === 'symfony-vite') {
            verify(
                is_link("$live/vendor/bin/tool") &&
                    file_get_contents("$live/vendor/bin/tool") === 'tool',
                'Links inside vendor must still work in the release',
            );
        }
        $cases = [
            'a linked frontend' => [
                ['web/frontend' => "$outside/frontend"],
                'This link leads outside the build: web/frontend',
            ],
            'a linked folder above the frontend' => [
                ['web' => "$outside/web"],
                'This link leads outside the build: web',
            ],
            'a linked output folder in the commit' => [
                ['web/frontend/dist' => "$outside/dist"],
                'This link leads outside the build: web/frontend/dist',
            ],
            'a link to nothing' => [
                ['web/frontend/dist' => "$outside/created"],
                'This link leads to nothing: web/frontend/dist',
            ],
            'a frontend linked to another folder of the commit' => [
                ['web/frontend' => '../other/frontend'],
                'Build folders must exist and must not be links: frontend',
            ],
            'a folder above the frontend linked inside the commit' => [
                ['web' => 'other'],
                'Build folders must exist and must not be links: frontend',
            ],
            'an output folder that the build linked' => [
                [],
                'Build folders must exist and must not be links: dist',
                ['web/frontend/link-output' => "$outside/dist"],
            ],
            // The static profile would write its own .htaccess through this one.
            'a link that the build left in its output' => [
                [],
                'Public output must not contain symlinks.',
                ['web/frontend/link-after' => "dist/.htaccess $outside/created"],
            ],
        ];
        if ($profile === 'symfony-vite') {
            $cases += [
                'a linked backend' => [
                    ['api/backend' => "$outside/backend"],
                    'This link leads outside the build: api/backend',
                ],
                'a linked folder above the backend' => [
                    ['api' => $outside],
                    'This link leads outside the build: api',
                ],
                'a link where the built page goes' => [
                    ['api/backend/public/index.html' => "$outside/dist/index.html"],
                    'This link leads outside the build: api/backend/public/index.html',
                ],
                'a link that the build left where its page goes' => [
                    [],
                    'Public output must not contain symlinks.',
                    [
                        'web/frontend/link-after' => "../../api/backend/public/index.html $outside/dist/index.html",
                    ],
                ],
                // Inside the commit both of these reach its shared folder. In a release they would reach the host's, with .env.local.
                'a link that leads elsewhere after the move' => [
                    ['api/backend/data' => '../../shared'],
                    'This link leads outside the build: data',
                ],
                'a Composer package linked from elsewhere in the commit' => [
                    [],
                    'This link leads outside the build: vendor/acme/package',
                    ['api/backend/link-package' => '../../../../shared'],
                ],
                'a link whose target stays behind' => [
                    ['api/backend/data' => '../../web/frontend/public'],
                    'This link leads to nothing: data',
                ],
            ];
        }
        foreach ($cases as $case => $parts) {
            [$links, $expected] = $parts;
            $reason = $build($links, $parts[2] ?? []);
            verify(
                $listing() === $before,
                "$profile: $case must not change anything outside the build",
            );
            verify($reason === $expected, "$profile: $case must be refused, got: $reason");
            verify(
                readlink("$base/current") === $live && count(glob("$base/releases/*")) === 1,
                "$profile: $case must leave the live release alone",
            );
        }
    }

    // This project's own recipe, with the same stand-ins. It moves backend/ into the release.
    $base = "$root/recipe";
    mkdir("$base/control", 0700, true);
    copy(__DIR__ . '/../../scripts/o2switch/build-panel.sh', "$base/control/build.sh");
    // The recipe reads its address here.
    file_put_contents("$base/control/config.json", '{"url":"https://demo.example.com"}');
    $builder = new BuildFixtureDeployer(
        array_replace($config, [
            'root' => $base,
            'repository_path' => $nested,
            'php_bin' => "$bin/php",
            'composer_bin' => "$bin/composer",
            'node_bin_dir' => $bin,
            'profile' => 'custom',
            'custom_build_script' => "$base/control/build.sh",
            'health_mode' => 'symfony',
        ]),
    );
    $reason = $build(['README.md' => 'frontend/public/index.html', 'backend/self' => '.']);
    verify(
        $reason === '' && file_get_contents("$base/current/public/index.html") === '<html>',
        "recipe: an ordinary site must deploy, got: $reason",
    );
    $live = readlink("$base/current");
    verify(
        is_link("$live/vendor/bin/tool") && file_get_contents("$live/vendor/bin/tool") === 'tool',
        'recipe: links inside vendor must still work in the release',
    );
    foreach (
        [
            'a linked frontend' => [
                ['frontend' => "$outside/frontend"],
                'This link leads outside the build: frontend',
            ],
            'a linked output folder' => [
                ['frontend/dist' => "$outside/dist"],
                'This link leads outside the build: frontend/dist',
            ],
            'a linked backend' => [
                ['backend' => "$outside/backend"],
                'This link leads outside the build: backend',
            ],
            'a link where the built page goes' => [
                ['backend/public/index.html' => "$outside/dist/index.html"],
                'This link leads outside the build: backend/public/index.html',
            ],
            'a link that the build left in its output' => [
                [],
                'Public output must not contain symlinks.',
                ['frontend/link-after' => "dist/.htaccess $outside/created"],
            ],
            // Both of these work inside the commit, but not from the release.
            'a link whose target stays behind' => [
                ['backend/data' => '../shared'],
                'This link leads to nothing: data',
            ],
            'a Composer package linked from elsewhere in the commit' => [
                [],
                'This link leads to nothing: vendor/acme/package',
                ['backend/link-package' => '../../../shared'],
            ],
        ]
        as $case => $parts
    ) {
        [$links, $expected] = $parts;
        $reason = $build($links, $parts[2] ?? []);
        verify($listing() === $before, "recipe: $case must not change anything outside the build");
        verify($reason === $expected, "recipe: $case must be refused, got: $reason");
        verify(
            readlink("$base/current") === $live && count(glob("$base/releases/*")) === 1,
            "recipe: $case must leave the live release alone",
        );
    }

    // Every poll writes to control.log. Without rotation it would fill up and then record nothing more.
    // This deployer has just built, so its current log is still that of a release.
    $log = "$base/logs/control.log";
    foreach (['a', 'b'] as $letter) {
        file_put_contents($log, str_repeat($letter, 1_000_001));
        $builder->command('disable');
        verify(
            !file_exists($log) &&
                file_get_contents("$log.previous", false, null, 0, 1) === $letter &&
                filesize("$log.previous") === 1_000_001,
            'A full control.log must replace the previous one',
        );
    }
    file_put_contents($log, 'recent');
    $builder->command('disable');
    verify(
        file_get_contents($log) === 'recent' && is_file("$log.previous"),
        'A short control.log must stay',
    );
    echo "Hosting deployer tests passed.\n";
} finally {
    HostingDeployer::removeTree($root);
}
