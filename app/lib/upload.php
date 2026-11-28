<?php
declare(strict_types=1);
require_once __DIR__ . '/archive.php';

function storeSshUpload(array $upload, string $dir, bool $overwrite): void {
    if (($upload['error'] ?? null) !== UPLOAD_ERR_OK ||
        !isset($upload['name'], $upload['tmp_name']) ||
        !is_string($upload['name']) || !is_string($upload['tmp_name']) ||
        !preg_match('/\.(tar\.gz|tgz)$/iD', $upload['name']) ||
        !is_uploaded_file($upload['tmp_name'])) {
        throw new RuntimeException('Select a valid .tar.gz or .tgz upload');
    }
    umask(0077);
    $lock = fopen($dir . '/restore.lock', 'c');
    if (!$lock) throw new RuntimeException('Cannot open archive lock');
    $temp = null;
    try {
        if (!flock($lock, LOCK_EX | LOCK_NB)) {
            throw new RuntimeException('Archive operation in progress; try again');
        }
        $target = $dir . '/ssh-keys.tar.gz';
        if (is_link($target) || (file_exists($target) && !is_file($target))) {
            throw new RuntimeException('Invalid stored archive path');
        }
        if (file_exists($target) && !$overwrite) {
            throw new RuntimeException('Overwrite confirmation required');
        }
        $temp = tempnam($dir, '.upload-');
        if ($temp === false) {
            $temp = null;
            throw new RuntimeException('Cannot create temporary archive');
        }
        if (!move_uploaded_file($upload['tmp_name'], $temp) || !chmod($temp, 0600)) {
            throw new RuntimeException('Cannot store uploaded archive');
        }
        readSshArchive($temp);
        if (!rename($temp, $target)) {
            throw new RuntimeException('Cannot replace stored archive');
        }
        $temp = null;
    } finally {
        if ($temp !== null) unlink($temp);
        flock($lock, LOCK_UN);
        fclose($lock);
    }
}
