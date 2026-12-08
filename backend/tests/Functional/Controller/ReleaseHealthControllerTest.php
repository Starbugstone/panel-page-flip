<?php

declare(strict_types=1);

namespace App\Tests\Functional\Controller;

use Symfony\Bundle\FrameworkBundle\Test\WebTestCase;

final class ReleaseHealthControllerTest extends WebTestCase
{
    public function testTheDeploymentProbeIsPublic(): void
    {
        $client = self::createClient();
        $client->request('GET', '/api/health?check=release-probe');

        self::assertResponseIsSuccessful();
        self::assertSame('{"status":"ok"}', $client->getResponse()->getContent());
    }
}
