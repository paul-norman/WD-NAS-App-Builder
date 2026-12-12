<?php
declare(strict_types=1);
require_once __DIR__ . '/archive.php';

function restoreSshArchive(string $archive): void {
    if (posix_geteuid() !== 0) {
        throw new RuntimeException('Restoration requires root');
    }
    umask(0077);
    $entries = readSshArchive($archive);
    $home = '/home/root';
    if (realpath($home) !== $home || !is_dir($home)) {
        throw new RuntimeException('Unexpected root home directory');
    }
    $dirs = ['.ssh' => true];
    $files = [];
    foreach ($entries as $name => $entry) {
        if ($entry['directory']) $dirs[$name] = true;
        else $files[$name] = $entry['data'];
        for ($parent = dirname($name); $parent !== '.'; $parent = dirname($parent)) {
            $dirs[$parent] = true;
        }
    }
    uksort($dirs, function ($a, $b) {
        return substr_count($a, '/') <=> substr_count($b, '/') ?: strcmp($a, $b);
    });
    // Check all destination conflicts before making changes.
    foreach ($dirs as $name => $_) {
        $path = $home . '/' . $name;
        if (is_link($path) || (file_exists($path) && !is_dir($path))) {
            throw new RuntimeException('Directory conflict');
        }
    }
    foreach ($files as $name => $data) {
        $path = $home . '/' . $name;
        if (is_link($path) || (file_exists($path) && !is_file($path))) {
            throw new RuntimeException('File conflict');
        }
    }
    $free = disk_free_space($home);
    if ($free === false || $free < 4 * 1024 * 1024) {
        throw new RuntimeException('Insufficient free space');
    }
    foreach ($dirs as $name => $_) {
        $path = $home . '/' . $name;
        if ((!is_dir($path) && !mkdir($path, 0700)) ||
            !chown($path, 0) || !chgrp($path, 0) || !chmod($path, 0700)) {
            throw new RuntimeException('Cannot prepare SSH directory');
        }
    }
    foreach ($files as $name => $data) {
        $path = $home . '/' . $name;
        $temp = dirname($path) . '/.ssh-auto-key-' . bin2hex(random_bytes(12));
        $handle = fopen($temp, 'xb');
        if ($handle === false) throw new RuntimeException('Cannot create temporary file');
        try {
            try {
                if (fwrite($handle, $data) !== strlen($data) || !fflush($handle)) {
                    throw new RuntimeException('Cannot write SSH file');
                }
            } finally {
                fclose($handle);
            }
            if (!chown($temp, 0) || !chgrp($temp, 0) || !chmod($temp, 0600) ||
                !rename($temp, $path)) {
                throw new RuntimeException('Cannot replace SSH file');
            }
        } finally {
            if (file_exists($temp)) unlink($temp);
        }
    }
}
