<?php
declare(strict_types=1);
require_once __DIR__ . '/lib/restore.php';
umask(0077);
if (PHP_SAPI !== 'cli' || posix_geteuid() !== 0) exit(1);
$mode = $argv[1] ?? '';
if (!in_array($mode, ['auto', 'manual'], true)) exit(1);
$dir = dirname(__DIR__) . '/_SshAutoKey';
if (!is_dir($dir) || is_link($dir)) exit(1);
$lock = fopen($dir . '/restore.lock', 'c');
if (!$lock || !flock($lock, LOCK_EX | LOCK_NB)) exit(1);
try {
    if (file_exists($dir . '/disabled')) throw new RuntimeException('Application is stopped');
    $done = '/tmp/SshAutoKey.done';
    if ($mode === 'auto' && file_exists($done)) exit(0);
    $archive = $dir . '/ssh-keys.tar.gz';
    if (!file_exists($archive)) {
        if ($mode === 'manual') throw new RuntimeException('No archive configured');
        $status = 'No archive configured';
    } else {
        restoreSshArchive($archive);
        if ($mode === 'auto' && !touch($done)) {
            throw new RuntimeException('Cannot record boot completion');
        }
        $status = 'Restoration successful';
    }
    $code = 0;
} catch (Throwable $e) {
    $status = 'Restoration failed: ' . $e->getMessage();
    $code = 1;
} finally {
    if (isset($status)) {
        if (file_put_contents($dir . '/last-status', date('c') . ' ' . $mode . ': ' . $status . PHP_EOL) === false) $code = 1;
    }
    flock($lock, LOCK_UN);
    fclose($lock);
}
exit($code);
