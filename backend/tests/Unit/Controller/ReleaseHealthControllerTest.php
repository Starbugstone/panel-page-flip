<?php

declare(strict_types=1);

namespace App\Tests\Unit\Controller;

use App\Controller\ReleaseHealthController;
use Doctrine\DBAL\Connection;
use Doctrine\DBAL\Exception;
use PHPUnit\Framework\TestCase;
use Symfony\Component\Filesystem\Filesystem;

final class ReleaseHealthControllerTest extends TestCase
{
    private string $publicDirectory;

    protected function setUp(): void
    {
        $this->publicDirectory = sys_get_temp_dir().'/release-health-'.bin2hex(random_bytes(6));
        mkdir($this->publicDirectory);
    }

    protected function tearDown(): void
    {
        (new Filesystem())->remove($this->publicDirectory);
    }

    public function testTheReadyResponseIdentifiesAnEmptyButInstalledRelease(): void
    {
        $release = str_repeat('a', 40).'-20261208120000-01234567';
        file_put_contents($this->publicDirectory.'/release.txt', $release."\n");
        file_put_contents($this->publicDirectory.'/index.html', '<!doctype html>');
        $connection = $this->createMock(Connection::class);
        $connection->expects(self::once())->method('fetchOne')->willReturn(false);

        $response = (new ReleaseHealthController($connection, $this->publicDirectory))();

        self::assertSame(200, $response->getStatusCode());
        self::assertSame('{"status":"ok"}', $response->getContent());
        self::assertSame($release, $response->headers->get('X-Release-Id'));
        self::assertTrue($response->headers->hasCacheControlDirective('no-store'));
    }

    public function testDatabaseFailureKeepsTheReleaseIdentityAndOmitsDetails(): void
    {
        $release = str_repeat('b', 40).'-20261208120000-01234567';
        file_put_contents($this->publicDirectory.'/release.txt', $release);
        $connection = $this->createMock(Connection::class);
        $connection->method('fetchOne')->willThrowException(new Exception('Private connection details'));

        $response = (new ReleaseHealthController($connection, $this->publicDirectory))();

        self::assertSame(503, $response->getStatusCode());
        self::assertSame('{"status":"unavailable"}', $response->getContent());
        self::assertSame($release, $response->headers->get('X-Release-Id'));
        self::assertTrue($response->headers->hasCacheControlDirective('no-store'));
    }

    public function testMissingShellFailsAndAnInvalidMarkerIsIgnored(): void
    {
        file_put_contents($this->publicDirectory.'/release.txt', "unexpected\nmarker");
        $connection = $this->createMock(Connection::class);

        $response = (new ReleaseHealthController($connection, $this->publicDirectory))();

        self::assertSame(503, $response->getStatusCode());
        self::assertFalse($response->headers->has('X-Release-Id'));
    }
}
