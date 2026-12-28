<?php

declare(strict_types=1);

namespace App\Tests\Unit\Configuration;

use PHPUnit\Framework\TestCase;
use Symfony\Component\Filesystem\Filesystem;
use Symfony\Component\Process\Process;

/**
 * PHP can keep executing the previous release's cached front controller after
 * `current` moves. Running the old file directly reproduces that.
 */
final class FrontControllerReleaseSwitchTest extends TestCase
{
    private string $root;

    protected function setUp(): void
    {
        $this->root = (string) realpath(sys_get_temp_dir()).'/front-controller-'.bin2hex(random_bytes(6));
        foreach (['releases/old', 'releases/new', 'elsewhere/new', 'plain/old'] as $release) {
            $this->makeRelease($this->root.'/'.$release);
        }
    }

    protected function tearDown(): void
    {
        (new Filesystem())->remove($this->root);
    }

    public function testACachedFrontControllerRunsTheCurrentRelease(): void
    {
        symlink($this->root.'/releases/new', $this->root.'/current');

        self::assertSame($this->root.'/releases/new', $this->serve('releases/old'));
        self::assertSame($this->root.'/releases/new', $this->serve('releases/new'));
    }

    /** @dataProvider linksThatMustNotBeFollowed */
    public function testItRunsItsOwnReleaseOtherwise(?string $target, string $served): void
    {
        if ($target !== null) {
            symlink($this->root.'/'.$target, $this->root.'/current');
        }

        self::assertSame($this->root.'/'.$served, $this->serve($served));
    }

    /** @return iterable<string, array{?string, string}> */
    public static function linksThatMustNotBeFollowed(): iterable
    {
        yield 'no link' => [null, 'releases/old'];
        yield 'missing release' => ['releases/gone', 'releases/old'];
        yield 'outside the releases' => ['elsewhere/new', 'releases/old'];
        yield 'not a release directory' => ['releases/new', 'plain/old'];
    }

    private function makeRelease(string $directory): void
    {
        $files = new Filesystem();
        $files->copy(dirname(__DIR__, 3).'/public/index.php', $directory.'/public/index.php');
        // Like Symfony Runtime: the script it loads decides which application runs.
        $files->dumpFile($directory.'/vendor/autoload_runtime.php', <<<'PHP'
            <?php
            $app = require $_SERVER['SCRIPT_FILENAME'];
            echo is_callable($app) && $_SERVER['SCRIPT_FILENAME'] === dirname(__DIR__).'/public/index.php' ? dirname(__DIR__) : 'wrong application';
            exit;
            PHP);
    }

    private function serve(string $release): string
    {
        $process = new Process([\PHP_BINARY, $this->root.'/'.$release.'/public/index.php']);
        $process->mustRun();

        return $process->getOutput();
    }
}
