<?php
/* Shared disk discovery and snapshot metadata for web and CLI. */
declare(strict_types=1);
const SOURCE_ROOT = '/mnt/HD/HD_a2';
const SHARE_ROOT = '/shares';
const CONFIG_DIR = '.backupmanager';
const CONFIG_FILE = 'config.json';
function mountDecode(string $s): string { return preg_replace_callback('/\\\\([0-7]{3})/', static fn($m) => chr(octdec($m[1])), $s); }
function isUsbBlockDevice(string $device): bool {
    if (strpos($device, '/dev/') !== 0) return false;
    $name = basename($device);
    // Map /dev/mapper/LUKS names to their dm-N kernel block device.
    $stat = @stat($device);
    if ($stat === false) return false;
    $major = ($stat['rdev'] >> 8) & 0xfff;
    $minor = ($stat['rdev'] & 0xff) | (($stat['rdev'] >> 12) & 0xfff00);
    $sys = realpath('/sys/dev/block/' . $major . ':' . $minor);
    if ($sys === false) return false;
    return blockPathIsUsb($sys, []);
}
function blockPathIsUsb(string $sys, array $seen): bool {
    if (isset($seen[$sys])) return false;
    $seen[$sys] = true;
    // Direct USB devices contain a USB bus segment in their sysfs ancestry.
    if (preg_match('#/usb[0-9]+/#', $sys)) return true;
    // Device-mapper layers expose underlying block devices as slaves.
    foreach (glob($sys . '/slaves/*') ?: [] as $slave) {
        $underlying = realpath($slave);
        if ($underlying !== false && blockPathIsUsb($underlying, $seen)) return true;
    }
    return false;
}
function mounts(): array {
    $out = [];
    foreach (@file('/proc/mounts', FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        $p = preg_split('/\s+/', trim($line));
        if (count($p) < 3) continue;
        [$device,$mount,$type] = $p;
        $mount = mountDecode($mount);
        if ($type !== 'ext4' || strpos($mount, '/mnt/') !== 0 || $mount === SOURCE_ROOT || strpos($mount, SOURCE_ROOT . '/') === 0 || !isUsbBlockDevice(mountDecode($device))) continue;
        if (!is_dir($mount)) continue;
        $out[$mount] = ['path'=>$mount, 'device'=>mountDecode($device), 'type'=>$type];
    }
    ksort($out);
    return $out;
}
function diskUuid(string $device): ?string {
    if (strpos($device, '/dev/') !== 0) return null;
    $cmd = '/usr/bin/blkid -s UUID -o value ' . escapeshellarg($device) . ' 2>/dev/null';
    $value = trim((string) shell_exec($cmd));
    return preg_match('/^[a-zA-Z0-9-]{8,80}$/D', $value) ? $value : null;
}
function sources(): array {
    $out = []; $base = realpath(SOURCE_ROOT);
    if ($base === false) return [];
    foreach (scandir(SHARE_ROOT) ?: [] as $name) {
        if ($name === '.' || $name === '..') continue;
        $link = SHARE_ROOT . '/' . $name;
        if (!is_link($link)) continue;
        $target = realpath($link);
        if ($target === false || !is_dir($target) || dirname($target) !== $base) continue;
        $out[$name] = $target;
    }
    ksort($out, SORT_NATURAL | SORT_FLAG_CASE);
    return $out;
}
function configPath(string $mount): string { return $mount . '/' . CONFIG_DIR . '/' . CONFIG_FILE; }
function readConfig(string $mount): ?array {
    $file = configPath($mount);
    if (!is_file($file) || is_link($file)) return null;
    $config = json_decode((string) @file_get_contents($file), true);
    if (!is_array($config) || ($config['version'] ?? null) !== 1 || !isset($config['sources']) || !is_array($config['sources'])) return null;
    return $config;
}
function bmSize(float $bytes): string {
    return number_format($bytes / 1073741824, 1) . ' GiB';
}
function snapshots(string $mount): array {
    $dir = $mount . '/backup';
    if (!is_dir($dir) || is_link($dir)) return [];
    $out = [];
    foreach (scandir($dir) ?: [] as $name) {
        if (!preg_match('/^backup_(\d{8})_(\d{6})$/D', $name, $m) || !is_dir($dir . '/' . $name) || is_link($dir . '/' . $name)) continue;
        $dt = DateTimeImmutable::createFromFormat('!Ymd_His', $m[1] . '_' . $m[2]);
        if (!$dt || $dt->format('Ymd_His') !== $m[1] . '_' . $m[2]) continue;
        $out[] = ['name'=>$name, 'date'=>$dt->format('d M Y, H:i:s')];
    }
    usort($out, static fn($a,$b) => strcmp($b['name'], $a['name']));
    return $out;
}
