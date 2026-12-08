<?php
/**
 * Persistent, root-only state for USB devices successfully detached by EDM.
 * A marker is created only after the privileged helper verifies unbinding and
 * removal of the block-device sysfs entry.
 */
function edm_usb_eject_marker_directory($dataPath)
{
    if (!is_string($dataPath) || $dataPath === '' || !is_dir($dataPath)
        || is_link($dataPath)) throw new RuntimeException('Private data directory unavailable.');
    $directory = $dataPath . '/ejected-usb';
    if (!file_exists($directory)) {
        if (!mkdir($directory, 0700)) throw new RuntimeException('Cannot create eject state directory.');
        chown($directory, 0);
        chgrp($directory, 0);
        chmod($directory, 0700);
    }
    $stat = @lstat($directory);
    if ($stat === false || (($stat['mode'] & 0170000) !== 0040000)
        || $stat['uid'] !== 0 || (($stat['mode'] & 0777) !== 0700)
        || is_link($directory)) throw new RuntimeException('Eject state directory is insecure.');
    return $directory;
}

function edm_usb_eject_port_valid($port)
{
    return is_string($port)
        && preg_match('/^[0-9]+-[0-9]+(?:\\.[0-9]+)*$/D', $port) === 1;
}

function edm_usb_eject_write_marker($dataPath, $record)
{
    if (!is_array($record) || !isset($record['port'], $record['vid'], $record['pid'],
        $record['serial'], $record['busnum'], $record['devnum'], $record['disk_name'], $record['disk_size_sectors'],
        $record['partitions'], $record['ejected_at'])
        || !edm_usb_eject_port_valid($record['port'])
        || !preg_match('/^[a-fA-F0-9]{4}$/D', $record['vid'])
        || !preg_match('/^[a-fA-F0-9]{4}$/D', $record['pid'])
        || !is_string($record['serial']) || strlen($record['serial']) > 512
        || (strlen($record['serial']) % 2) !== 0
        || !preg_match('/^[a-fA-F0-9]*$/D', $record['serial'])
        || !is_string($record['busnum']) || !preg_match('/^[0-9]+$/D', $record['busnum'])
        || !is_string($record['devnum']) || !preg_match('/^[0-9]+$/D', $record['devnum'])
        || !preg_match('/^sd[a-z]+$/D', $record['disk_name'])
        || !is_string($record['disk_size_sectors'])
        || !preg_match('/^[1-9][0-9]*$/D', $record['disk_size_sectors'])
        || !is_string($record['partitions']) || strlen($record['partitions']) > 4096
        || !is_int($record['ejected_at']) || $record['ejected_at'] <= 0) {
        throw new RuntimeException('Invalid eject marker data.');
    }
    $directory = edm_usb_eject_marker_directory($dataPath);
    $path = $directory . '/' . $record['port'] . '.json';
    if (is_link($path)) throw new RuntimeException('Eject marker must not be a symbolic link.');
    $json = json_encode($record, JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR);
    $temporary = tempnam($directory, '.eject-');
    if ($temporary === false) throw new RuntimeException('Cannot create eject marker.');
    try {
        $payload = $json . "\n";
        $written = file_put_contents($temporary, $payload, LOCK_EX);
        if ($written !== strlen($payload) || !chown($temporary, 0)
            || !chgrp($temporary, 0) || !chmod($temporary, 0600)
            || !rename($temporary, $path)) {
            throw new RuntimeException('Cannot securely save eject marker.');
        }
    } finally {
        if (file_exists($temporary)) @unlink($temporary);
    }
    return true;
}

/**
 * Return markers for ports which remain physically unbound. A reconnected
 * device is detected by the USB driver's binding symlink and clears its marker.
 */
function edm_usb_eject_read_markers($dataPath, $sysUsbDevices = '/sys/bus/usb/devices',
    $usbDriver = '/sys/bus/usb/drivers/usb')
{
    $directory = edm_usb_eject_marker_directory($dataPath);
    $files = @scandir($directory);
    if (!is_array($files)) throw new RuntimeException('Cannot read eject state.');
    $result = array();
    foreach ($files as $file) {
        if (!preg_match('/^([0-9]+-[0-9]+(?:\\.[0-9]+)*)\\.json$/D', $file, $match)) continue;
        $port = $match[1];
        $path = $directory . '/' . $file;
        $stat = @lstat($path);
        if ($stat === false || (($stat['mode'] & 0170000) !== 0100000)
            || $stat['uid'] !== 0 || (($stat['mode'] & 0777) !== 0600)
            || is_link($path)) throw new RuntimeException('Eject marker permissions are invalid.');
        $decoded = json_decode((string)file_get_contents($path), true);
        if (!is_array($decoded) || !isset($decoded['port'], $decoded['vid'], $decoded['pid'],
            $decoded['serial'], $decoded['busnum'], $decoded['devnum'], $decoded['disk_name'],
            $decoded['disk_size_sectors'], $decoded['partitions'], $decoded['ejected_at'])
            || $decoded['port'] !== $port
            || !preg_match('/^[a-fA-F0-9]{4}$/D', $decoded['vid'])
            || !preg_match('/^[a-fA-F0-9]{4}$/D', $decoded['pid'])
            || !is_string($decoded['serial']) || !preg_match('/^[a-fA-F0-9]*$/D', $decoded['serial'])
            || !is_string($decoded['busnum']) || !preg_match('/^[0-9]+$/D', $decoded['busnum'])
            || !is_string($decoded['devnum']) || !preg_match('/^[0-9]+$/D', $decoded['devnum'])
            || !is_string($decoded['disk_name']) || !preg_match('/^sd[a-z]+$/D', $decoded['disk_name'])
            || !is_string($decoded['disk_size_sectors']) || !preg_match('/^[1-9][0-9]*$/D', $decoded['disk_size_sectors'])
            || !is_string($decoded['partitions']) || !is_int($decoded['ejected_at'])) {
            throw new RuntimeException('Eject marker data is invalid.');
        }
        $binding = rtrim($usbDriver, '/') . '/' . $port;
        $reconnected = is_link($binding) || file_exists($binding);
        $usbPath = rtrim($sysUsbDevices, '/') . '/' . $port;
        if (!$reconnected && is_dir($usbPath)) {
            $currentBus = @file_get_contents($usbPath . '/busnum');
            $currentDev = @file_get_contents($usbPath . '/devnum');
            if ($currentBus === false || $currentDev === false
                || !preg_match('/^[0-9]+$/D', trim($currentBus))
                || !preg_match('/^[0-9]+$/D', trim($currentDev))) {
                throw new RuntimeException('USB reconnect state is incomplete.');
            }
            if (trim($currentBus) !== $decoded['busnum']
                || trim($currentDev) !== $decoded['devnum']) {
                $reconnected = true;
            }
        }
        // If the same serialised USB device was moved to another port, invalidate
        // the old marker as well. Serial-less devices are tracked by their port.
        if (!$reconnected && $decoded['serial'] !== '') {
            $entries = @scandir($sysUsbDevices);
            if (!is_array($entries)) throw new RuntimeException('Cannot inspect USB reconnections.');
            foreach ($entries as $entry) {
                if ($entry === '.' || $entry === '..' || !edm_usb_eject_port_valid($entry)) continue;
                $candidatePath = rtrim($sysUsbDevices, '/') . '/' . $entry;
                $candidateDriver = rtrim($usbDriver, '/') . '/' . $entry;
                if (!is_link($candidateDriver) && !file_exists($candidateDriver)) continue;
                $vendor = @file_get_contents($candidatePath . '/idVendor');
                $product = @file_get_contents($candidatePath . '/idProduct');
                $serial = @file_get_contents($candidatePath . '/serial');
                if ($vendor !== false && $product !== false && $serial !== false
                    && strtolower(trim($vendor)) === strtolower($decoded['vid'])
                    && strtolower(trim($product)) === strtolower($decoded['pid'])
                    && bin2hex(rtrim($serial, "\\r\\n")) === strtolower($decoded['serial'])) {
                    $reconnected = true;
                    break;
                }
            }
        }
        if ($reconnected) {
            if (!unlink($path)) throw new RuntimeException('Cannot clear reconnected USB marker.');
            continue;
        }
        // The device directory may disappear after physical removal. Keep the
        // verified marker visible until this device reconnects.
        $result[] = $decoded;
    }
    return $result;
}
