<?php
/* Execute a queued background operation. Never exposed as a web endpoint. */
declare(strict_types=1);
if (PHP_SAPI !== 'cli') { http_response_code(403); exit; }
require_once __DIR__ . '/storage.php';
require_once __DIR__ . '/backup.php';
require_once __DIR__ . '/pruning.php';
require_once __DIR__ . '/jobs.php';

set_time_limit(0);
$uuid = $argv[1] ?? '';
$id = $argv[2] ?? '';
$lock = null;
try {
    // The submitting request briefly holds the lock while launching us.
    for ($attempt = 0; $attempt < 100; $attempt++) {
        $lock = bm_job_lock($uuid);
        if ($lock !== null) break;
        usleep(100000);
    }
    if ($lock === null) exit(1);
    $state = bm_job_read($uuid);
    if ($state === null || ($state['id'] ?? '') !== $id || ($state['status'] ?? '') !== 'queued') exit(1);
    $state['status'] = 'running';
    $state['started'] = time();
    bm_job_write($uuid, $state);
    try {
        $mount = $state['mount'];
        $disk = mounts()[$mount] ?? null;
        if ($disk === null || diskUuid($disk['device']) !== $uuid) {
            throw new RuntimeException('Destination filesystem is no longer mounted or has changed.');
        }
        if (bm_backup_running($mount)) throw new RuntimeException('Another backup is running.');
        $config = readConfig($mount);
        switch ($state['operation']) {
            case 'backup':
                if ($config === null || ($config['filesystem_uuid'] ?? '') !== $uuid) {
                    throw new RuntimeException('Invalid destination configuration.');
                }
                $cancelPath = bm_job_cancel_path($uuid, $id);
                $message = bm_run_backup($mount, $disk, sources(), $config, static function () use ($cancelPath): bool {
                    clearstatcache(true, $cancelPath);
                    return is_file($cancelPath);
                }, static function () use ($uuid, $cancelPath, &$state): void {
                    $control = bm_job_control_lock($uuid);
                    try {
                        clearstatcache(true, $cancelPath);
                        if (is_file($cancelPath)) throw new RuntimeException('Backup cancelled. Incomplete snapshot retained.');
                        $state['finalising'] = true;
                        $state['phase'] = 'finalising';
                        bm_job_write($uuid, $state);
                    } finally {
                        fclose($control);
                    }
                }, static function () use ($uuid, &$state): void {
                    $state['phase'] = 'pruning';
                    bm_job_write($uuid, $state);
                });
                break;
            case 'prune':
                if ($config === null || ($config['filesystem_uuid'] ?? '') !== $uuid) {
                    throw new RuntimeException('Invalid destination configuration.');
                }
                $rules = bm_pruning_validate($config['pruning']['rules'] ?? bm_pruning_defaults());
                $count = bm_pruning_apply($mount, bm_pruning_plan($mount, $rules));
                $message = 'Pruned ' . $count . ' backup(s).';
                break;
            case 'delete':
                bm_delete_snapshot($mount, $state['snapshot'] ?? '');
                $message = 'Deleted backup: ' . $state['snapshot'];
                break;
            default:
                throw new RuntimeException('Unknown background operation.');
        }
        $state['status'] = 'complete';
        $state['message'] = $message;
    } catch (Throwable $e) {
        $state['status'] = 'error';
        $state['message'] = $e->getMessage();
    }
    if (isset($cancelPath) && is_file($cancelPath)) @unlink($cancelPath);
    $state['finished'] = time();
    bm_job_write($uuid, $state);
    exit($state['status'] === 'complete' ? 0 : 1);
} catch (Throwable $e) {
    fwrite(STDERR, $e->getMessage() . PHP_EOL);
    exit(1);
} finally {
    if (is_resource($lock)) fclose($lock);
}
