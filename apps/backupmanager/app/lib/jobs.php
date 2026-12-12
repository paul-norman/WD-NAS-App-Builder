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
    if ($state === null || !in_array($state['status'] ?? '', ['queued', 'running', 'interrupted'], true)) return $state;
    if (($state['status'] ?? '') === 'interrupted' && empty($state['recovery_pending'])) return $state;
    $state['status'] = 'interrupted';
    $state['message'] = 'Background operation was interrupted; inspect the destination before retrying.';
    $state['finished'] = $state['finished'] ?? time();
    $state['recovery_pending'] = false;
    if (($state['operation'] ?? '') === 'backup') {
        $mount = $state['mount'] ?? '';
        $disk = mounts()[$mount] ?? null;
        if ($disk === null || diskUuid($disk['device']) !== $uuid || bm_backup_running($mount)) {
            $state['recovery_pending'] = true;
            $state['message'] = 'Interrupted backup; waiting for safe destination recovery.';
        } else {
            $root = $mount . '/backup';
            $pointer = $root . '/running';
            if (is_link($root)) throw new RuntimeException('Unsafe backup directory during recovery.');
            if (is_link($pointer)) {
                $name = readlink($pointer);
                if (!is_string($name) || !preg_match('/^backup_[0-9]{8}_[0-9]{6}$/D', $name)
                    || !is_dir($root . '/' . $name) || is_link($root . '/' . $name)) {
                    throw new RuntimeException('Unsafe running snapshot pointer; inspect destination.');
                }
                if (realpath($root . '/current') === realpath($root . '/' . $name)
                    && !empty($state['finalising'])) {
                    bm_set_snapshot_status($mount, $name, 'Complete');
                } else {
                    bm_set_snapshot_status($mount, $name, 'Error');
                }
                if (!unlink($pointer)) throw new RuntimeException('Cannot clear interrupted backup pointer.');
            } elseif (file_exists($pointer)) {
                throw new RuntimeException('Unexpected running snapshot path; inspect destination.');
            }
        }
    }
    bm_job_write($uuid, $state);
    return $state;
}

function bm_job_submit(string $uuid, string $mount, string $operation, string $snapshot = ''): array {
    if (!in_array($operation, ['backup', 'prune', 'delete'], true)) {
        throw new RuntimeException('Invalid background operation.');
    }
    $lock = bm_job_lock($uuid);
    if ($lock === null) throw new RuntimeException('A destination operation is already running.');
    try {
        $previous = bm_job_read($uuid);
        // A freshly queued job reserves the destination during worker startup.
        if (($previous['status'] ?? '') === 'queued' && time() - (int) ($previous['queued'] ?? 0) < 30) {
            throw new RuntimeException('A destination operation is already starting.');
        }
        $recovered = bm_job_reconcile($uuid);
        if (!empty($recovered['recovery_pending'])) throw new RuntimeException('Interrupted backup recovery is pending.');
        if (bm_backup_running($mount)) throw new RuntimeException('A backup is already running.');
        $disk = mounts()[$mount] ?? null;
        if ($disk === null || diskUuid($disk['device']) !== $uuid) {
            throw new RuntimeException('Destination filesystem has changed.');
        }
        $state = [
            'id' => bin2hex(random_bytes(16)),
            'mount' => $mount,
            'operation' => $operation,
            'snapshot' => $snapshot,
            'status' => 'queued',
            'queued' => time(),
            'message' => ''
        ];
        bm_job_write($uuid, $state);
        $command = 'nohup php ' . escapeshellarg(__DIR__ . '/worker.php')
            . ' ' . escapeshellarg($uuid) . ' ' . escapeshellarg($state['id'])
            . ' </dev/null >>' . escapeshellarg(bm_job_path($uuid) . '.log') . ' 2>&1 &';
        exec($command, $output, $exit);
        if ($exit !== 0) {
            $state['status'] = 'error';
            $state['message'] = 'Could not launch background worker.';
            $state['finished'] = time();
            bm_job_write($uuid, $state);
            throw new RuntimeException($state['message']);
        }
        return $state;
    } finally {
        flock($lock, LOCK_UN);
        fclose($lock);
    }
}

function bm_job_status(string $uuid): ?array {
    $lock = bm_job_lock($uuid);
    if ($lock === null) return bm_job_read($uuid);
    try {
        $state = bm_job_read($uuid);
        if (($state['status'] ?? '') === 'queued' && time() - (int) ($state['queued'] ?? 0) < 30) {
            return $state;
        }
        return bm_job_reconcile($uuid);
    } finally {
        flock($lock, LOCK_UN);
        fclose($lock);
    }
}

function bm_job_busy(?array $state): bool {
    return in_array($state['status'] ?? '', ['queued', 'running'], true);
}

function bm_job_cancel_path(string $uuid, string $id): string {
    if (!preg_match('/^[a-f0-9]{32}$/D', $id)) throw new RuntimeException('Invalid job ID.');
    return bm_job_path($uuid) . '-' . $id . '.cancel';
}

// Short-lived control lock, separate from the operation lock.
function bm_job_control_lock(string $uuid) {
    $handle = fopen(bm_job_path($uuid) . '.control', 'c');
    if ($handle === false) throw new RuntimeException('Cannot open job control lock.');
    if (!flock($handle, LOCK_EX)) {
        fclose($handle);
        throw new RuntimeException('Cannot acquire job control lock.');
    }
    return $handle;
}

function bm_job_request_stop(string $uuid, string $mount): bool {
    $lock = bm_job_control_lock($uuid);
    try {
        $state = bm_job_read($uuid);
        if (!bm_job_busy($state) || $state['operation'] !== 'backup' || $state['mount'] !== $mount
            || !empty($state['finalising'])) return false;
        if (file_put_contents(bm_job_cancel_path($uuid, $state['id']), 'stop', LOCK_EX) === false) {
            throw new RuntimeException('Cannot record stop request.');
        }
        bm_stop_backup($mount);
        return true;
    } finally {
        fclose($lock);
    }
}
