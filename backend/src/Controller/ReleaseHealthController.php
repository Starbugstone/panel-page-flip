<?php

declare(strict_types=1);

namespace App\Controller;

use Doctrine\DBAL\Connection;
use Doctrine\DBAL\Exception;
use Symfony\Component\DependencyInjection\Attribute\Autowire;
use Symfony\Component\HttpKernel\Attribute\AsController;
use Symfony\Component\HttpFoundation\JsonResponse;
use Symfony\Component\Routing\Attribute\Route;

#[AsController]
final class ReleaseHealthController
{
    public function __construct(
        private readonly Connection $database,
        #[Autowire('%kernel.project_dir%/public')]
        private readonly string $publicDirectory,
    ) {
    }

    #[Route('/api/health', name: 'release_health', methods: ['GET'])]
    public function __invoke(): JsonResponse
    {
        $headers = ['Cache-Control' => 'no-store'];
        $marker = $this->publicDirectory.'/release.txt';
        if (is_readable($marker)) {
            $release = trim((string) file_get_contents($marker, false, null, 0, 128));
            if (preg_match('/^[a-f0-9]{40}-[0-9]{14}-[a-f0-9]{8}$/D', $release)) {
                $headers['X-Release-Id'] = $release;
            }
        }

        try {
            // Read a core table to distinguish a reachable database from an
            // installed schema. An empty library is ready as well.
            $this->database->fetchOne('SELECT id FROM comic LIMIT 1');
            $ready = is_readable($this->publicDirectory.'/index.html');
        } catch (Exception) {
            $ready = false;
        }

        return new JsonResponse(
            ['status' => $ready ? 'ok' : 'unavailable'],
            $ready ? 200 : 503,
            $headers,
        );
    }
}
