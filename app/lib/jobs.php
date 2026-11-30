<?php
/* Background job state and exclusive destination locks, PHP 7.4. */
declare(strict_types=1);
require_once __DIR__ . '/auth.php';

function bm_job_path(string $uuid): string {
    if (!preg_match('/^[a-zA-Z0-9-]{8,80}$/D', $uuid)) {
        throw new RuntimeException('Invalid destination UUID.');
    }
    return bm_data_dir() . '/job-' . strtolower($uuid);
}

// Keep the lock file in place: unlinking it could create two independent locks.
function bm_job_lock(string $uuid) {
    $handle = fopen(bm_job_path($uuid) . '.lock', 'c');
    if ($handle === false) throw new RuntimeException('Cannot open job lock.');
    if (!flock($handle, LOCK_EX | LOCK_NB)) {
        fclose($handle);
        return null;
    }
    return $handle;
}

function bm_job_write(string $uuid, array $state): void {
    $path = bm_job_path($uuid) . '.json';
    $tmp = tempnam(bm_data_dir(), '.job-');
    if ($tmp === false) throw new RuntimeException('Cannot create job state.');
    try {
        $json = json_encode($state, JSON_THROW_ON_ERROR | JSON_INVALID_UTF8_SUBSTITUTE);
        if (file_put_contents($tmp, $json) === false || !chmod($tmp, 0600) || !rename($tmp, $path)) {
            throw new RuntimeException('Cannot save job state.');
        }
    } finally {
        if (file_exists($tmp)) @unlink($tmp);
    }
}

function bm_job_read(string $uuid): ?array {
    $path = bm_job_path($uuid) . '.json';
    if (!is_file($path)) return null;
    $state = json_decode((string) file_get_contents($path), true, 512, JSON_THROW_ON_ERROR);
    if (!is_array($state)) throw new RuntimeException('Invalid job state.');
    return $state;
}

// Caller must hold the destination lock when reconciling an interrupted job.
function bm_job_reconcile(string $uuid): ?array {
    $state = bm_job_read($uuid);
    if ($state !== null && in_array($state['status'] ?? '', ['queued', 'running'], true)) {
        $state['status'] = 'interrupted';
        $state['message'] = 'Background operation was interrupted; inspect the destination before retrying.';
        $state['finished'] = time();
        bm_job_write($uuid, $state);
    }
    return $state;
}
