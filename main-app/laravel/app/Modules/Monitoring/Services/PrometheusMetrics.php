<?php

namespace App\Modules\Monitoring\Services;

use PDO;
use Prometheus\CollectorRegistry;
use Prometheus\Storage\PDO as PrometheusPdoStorage;

class PrometheusMetrics
{
    public function registry(): CollectorRegistry
    {
        // Each Laravel replica has its own container-local /tmp directory.
        $directory = sys_get_temp_dir() . '/ecommerce-prometheus';

        if (
            ! is_dir($directory)
            && ! mkdir($directory, 0775, true)
            && ! is_dir($directory)
        ) {
            throw new \RuntimeException(
                'Unable to create Prometheus metrics directory.'
            );
        }

        $databasePath = $directory . '/metrics.sqlite';

        $pdo = new PDO(
            'sqlite:' . $databasePath,
            null,
            null,
            [
                PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
                PDO::ATTR_TIMEOUT => 5,
            ]
        );

        // Improve SQLite behavior when requests update metrics concurrently.
        $pdo->exec('PRAGMA busy_timeout = 5000');
        $pdo->exec('PRAGMA journal_mode = WAL');

        $storage = new PrometheusPdoStorage($pdo);

        // Disable automatic default metrics; we will register only
        // the application metrics required by the assignment.
        return new CollectorRegistry($storage, false);
    }
}
