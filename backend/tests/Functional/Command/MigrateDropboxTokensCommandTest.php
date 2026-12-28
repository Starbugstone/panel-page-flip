<?php

declare(strict_types=1);

namespace App\Tests\Functional\Command;

use App\Service\AppDataEncryptionService;
use App\Tests\Factory\UserFactory;
use Doctrine\DBAL\Connection;
use Symfony\Bundle\FrameworkBundle\Console\Application;
use Symfony\Bundle\FrameworkBundle\Test\KernelTestCase;
use Symfony\Component\Console\Tester\CommandTester;
use Zenstruck\Foundry\Test\Factories;
use Zenstruck\Foundry\Test\ResetDatabase;

final class MigrateDropboxTokensCommandTest extends KernelTestCase
{
    use Factories;
    use ResetDatabase;

    public function testOnlyPlaintextTokensAreRewritten(): void
    {
        self::bootKernel();
        $connection = self::getContainer()->get(Connection::class);
        $encryption = self::getContainer()->get(AppDataEncryptionService::class);
        $legacyId = UserFactory::createOne()->getId();
        $currentId = UserFactory::createOne()->getId();
        $current = $encryption->encrypt('current-access');
        $connection->update('user', ['dropbox_access_token' => 'legacy-access'], ['id' => $legacyId]);
        $connection->update('user', ['dropbox_access_token' => $current], ['id' => $currentId]);

        $tester = new CommandTester((new Application(self::$kernel))->find('app:migrate-dropbox-tokens'));
        $tester->execute([]);

        $tester->assertCommandIsSuccessful();
        self::assertStringContainsString('for 1 user(s)', $tester->getDisplay());
        $stored = $connection->fetchAllKeyValue('SELECT id, dropbox_access_token FROM `user`');
        self::assertTrue($encryption->isEncrypted($stored[$legacyId]));
        self::assertSame('legacy-access', $encryption->decrypt($stored[$legacyId]));
        // Rewriting it would undo a disconnect or refresh made during a deployment.
        self::assertSame($current, $stored[$currentId]);
    }
}
