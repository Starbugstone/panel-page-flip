<?php

namespace App\Command;

use App\Service\AppDataEncryptionService;
use Doctrine\ORM\EntityManagerInterface;
use Symfony\Component\Console\Attribute\AsCommand;
use Symfony\Component\Console\Command\Command;
use Symfony\Component\Console\Input\InputInterface;
use Symfony\Component\Console\Output\OutputInterface;
use Symfony\Component\Console\Style\SymfonyStyle;

#[AsCommand(
    name: 'app:migrate-dropbox-tokens',
    description: 'Encrypts Dropbox tokens that are still stored as plaintext.',
)]
class MigrateDropboxTokensCommand extends Command
{
    public function __construct(
        private readonly EntityManagerInterface $entityManager,
        private readonly AppDataEncryptionService $encryption
    ) {
        parent::__construct();
    }

    protected function execute(InputInterface $input, OutputInterface $output): int
    {
        $io = new SymfonyStyle($input, $output);
        $connection = $this->entityManager->getConnection();
        $updated = [];

        // Read the stored columns: loading User entities would decrypt them. This
        // runs on a live site at every deployment, so a value that is already
        // encrypted, or that its owner changes meanwhile, must be left alone.
        foreach (['dropbox_access_token', 'dropbox_refresh_token'] as $column) {
            $stored = $connection->fetchAllKeyValue(
                "SELECT id, $column FROM `user` WHERE $column IS NOT NULL AND $column <> ''"
            );
            foreach ($stored as $id => $value) {
                if ($this->encryption->isEncrypted($value)) {
                    continue;
                }
                $changed = $connection->executeStatement(
                    "UPDATE `user` SET $column = :encrypted WHERE id = :id AND BINARY $column = :stored",
                    ['encrypted' => $this->encryption->encrypt($value), 'id' => $id, 'stored' => $value]
                );
                if ($changed > 0) {
                    $updated[$id] = true;
                }
            }
        }

        $io->success(sprintf('Encrypted Dropbox tokens for %d user(s).', count($updated)));

        return Command::SUCCESS;
    }
}
