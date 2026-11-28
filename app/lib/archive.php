<?php
// Restricted TAR reader for SSH Auto Key. PHP 7.4 compatible.
declare(strict_types=1);

function tarNumber(string $field): int {
    $field = trim($field, " \0");
    if ($field === '' || !preg_match('/^[0-7]{1,11}$/D', $field)) {
        throw new RuntimeException('Invalid TAR number');
    }
    $number = octdec($field);
    if ($number > PHP_INT_MAX) throw new RuntimeException('TAR number out of range');
    return (int) $number;
}

function readExact($stream, int $length): string {
    $data = '';
    while (strlen($data) < $length) {
        $part = gzread($stream, $length - strlen($data));
        if ($part === false || $part === '') {
            throw new RuntimeException('Truncated archive');
        }
        $data .= $part;
    }
    return $data;
}

// Return validated entries in memory; SSH archives should be small.
function readSshArchive(string $archive): array {
    $compressedLimit = 512 * 1024;
    $limit = 2 * 1024 * 1024;
    if (!is_file($archive) || is_link($archive) || filesize($archive) > $compressedLimit) {
        throw new RuntimeException('Invalid archive or archive too large');
    }
    $magic = file_get_contents($archive, false, null, 0, 3);
    if ($magic !== "\x1f\x8b\x08") {
        throw new RuntimeException('Expected gzip-compressed TAR archive');
    }
    // gzread can accept a stream with a missing gzip trailer.
    // Check integrity after bounded decompression, not before it.
    $stream = gzopen($archive, 'rb');
    if (!$stream) {
        throw new RuntimeException('Cannot open archive');
    }
    $entries = [];
    $total = 0;
    $zero = str_repeat("\0", 512);
    try {
        while (true) {
            $header = readExact($stream, 512);
            $total += 512;
            if ($total > $limit) {
                throw new RuntimeException('Archive exceeds size limit');
            }
            if ($header === $zero) {
                if (readExact($stream, 512) !== $zero) {
                    throw new RuntimeException('Invalid TAR ending');
                }
                $total += 512;
                if ($total > $limit) throw new RuntimeException('Archive exceeds size limit');
                while (!gzeof($stream)) {
                    $tail = gzread($stream, 8192);
                    if ($tail === false || ($tail === '' && !gzeof($stream))) {
                        throw new RuntimeException('Archive read failed');
                    }
                    $total += strlen($tail);
                    if ($total > $limit || trim($tail, "\0") !== '') {
                        throw new RuntimeException('Invalid archive padding');
                    }
                }
                break;
            }
            $checksum = array_sum(unpack('C*', substr_replace($header, str_repeat(' ', 8), 148, 8)));
            if ($checksum !== tarNumber(substr($header, 148, 8))) {
                throw new RuntimeException('Invalid TAR checksum');
            }
            $type = $header[156];
            if (!in_array($type, ["\0", '0', '5'], true)) {
                throw new RuntimeException('Unsupported TAR entry type');
            }
            $name = rtrim(substr($header, 0, 100), "\0");
            $magic = substr($header, 257, 6);
            if ($magic === "ustar\0") {
                $prefix = rtrim(substr($header, 345, 155), "\0");
                if ($prefix !== '') $name = $prefix . '/' . $name;
            } elseif ($magic !== 'ustar ' && $magic !== str_repeat("\0", 6)) {
                throw new RuntimeException('Unsupported TAR format');
            }
            if (substr($name, 0, 2) === './') $name = substr($name, 2);
            if ($type === '5') $name = rtrim($name, '/');
            if (!preg_match('~^\\.ssh(?:/[A-Za-z0-9_.@+ -]+)*$~D', $name)) {
                throw new RuntimeException('Invalid SSH archive path');
            }
            foreach (explode('/', $name) as $component) {
                if ($component === '.' || $component === '..') {
                    throw new RuntimeException('Invalid path component');
                }
            }
            if (isset($entries[$name]) || count($entries) >= 1024 || ($name === '.ssh' && $type !== '5')) {
                throw new RuntimeException('Duplicate or invalid entry');
            }
            $size = tarNumber(substr($header, 124, 12));
            if ($size > $limit - $total) throw new RuntimeException('Invalid entry size');
            $padded = (int) (ceil($size / 512) * 512);
            if ($padded > $limit - $total || ($type === '5' && $size !== 0)) {
                throw new RuntimeException('Invalid entry size');
            }
            $data = readExact($stream, $padded);
            $total += $padded;
            $entries[$name] = ['directory' => $type === '5', 'data' => substr($data, 0, $size)];
        }
    } finally {
        gzclose($stream);
    }
    $output = [];
    $status = 1;
    exec('gzip -t < ' . escapeshellarg($archive) . ' 2>&1', $output, $status);
    if ($status !== 0) throw new RuntimeException('Invalid or truncated gzip archive');
    if (!$entries) throw new RuntimeException('Empty archive');
    foreach ($entries as $name => $entry) {
        for ($parent = dirname($name); $parent !== '.'; $parent = dirname($parent)) {
            if (isset($entries[$parent]) && !$entries[$parent]['directory']) {
                throw new RuntimeException('Conflicting archive paths');
            }
        }
    }
    return $entries;
}
