<?php
/**
 * Read-only process usage check for locked USB LUKS disks.
 *
 * Match open file descriptors by the kernel block-device rdev value, not by
 * the descriptor symlink text. This also catches /dev/disk/by-id aliases.
 */
function edm_whole_usb_disk_process_fd_matches($fdStat, $deviceStats)
{
    if (!is_array($fdStat) || !isset($fdStat['mode'], $fdStat['rdev'])
        || (($fdStat['mode'] & 0170000) !== 0060000)) {
        return false;
    }
    foreach ($deviceStats as $deviceStat) {
        if (is_array($deviceStat) && isset($deviceStat['rdev'])
            && (string)$fdStat['rdev'] === (string)$deviceStat['rdev']) {
            return true;
        }
    }
    return false;
}

/**
 * Return complete=false whenever /proc or the target device nodes cannot be
 * inspected reliably. Callers must treat an incomplete result as unsafe.
 */
function edm_whole_usb_disk_process_usage($disk, $procRoot = '/proc', $devRoot = '/dev')
{
    if (!is_array($disk) || !isset($disk['name'], $disk['partitions'])
        || !preg_match('/^[a-zA-Z0-9._+-]+$/D', $disk['name'])
        || !is_array($disk['partitions'])) {
        return array('complete' => false, 'in_use' => false);
    }

    $deviceStats = array();
    $names = array_merge(array($disk['name']), $disk['partitions']);
    foreach (array_unique($names) as $name) {
        if (!is_string($name) || !preg_match('/^[a-zA-Z0-9._+-]+$/D', $name)) {
            return array('complete' => false, 'in_use' => false);
        }
        $stat = @stat(rtrim($devRoot, '/') . '/' . $name);
        if (!is_array($stat) || !isset($stat['mode'], $stat['rdev'])
            || (($stat['mode'] & 0170000) !== 0060000)) {
            return array('complete' => false, 'in_use' => false);
        }
        $deviceStats[] = $stat;
    }

    $processes = @scandir($procRoot);
    if (!is_array($processes)) {
        return array('complete' => false, 'in_use' => false);
    }
    foreach ($processes as $pid) {
        if (!preg_match('/^[0-9]+$/D', $pid)) continue;
        $processPath = rtrim($procRoot, '/') . '/' . $pid;
        if (!is_dir($processPath)) continue;

        $fdPath = $processPath . '/fd';
        $fds = @scandir($fdPath);
        if (!is_array($fds)) {
            // The process may have exited between the /proc listing and scan.
            if (!is_dir($processPath)) continue;
            return array('complete' => false, 'in_use' => false);
        }
        foreach ($fds as $fd) {
            if ($fd === '.' || $fd === '..') continue;
            $descriptor = $fdPath . '/' . $fd;
            $fdStat = @stat($descriptor);
            if (!is_array($fdStat)) {
                // A descriptor can close while the scan is in progress.
                if (@readlink($descriptor) === false) continue;
                return array('complete' => false, 'in_use' => false);
            }
            if (edm_whole_usb_disk_process_fd_matches($fdStat, $deviceStats)) {
                return array('complete' => true, 'in_use' => true);
            }
        }
    }
    return array('complete' => true, 'in_use' => false);
}

/** Determine whether this physical disk contains a locked LUKS partition. */
function edm_whole_usb_disk_has_locked_luks_partition($disk, $devices, $mappers)
{
    if (!is_array($disk) || !isset($disk['partitions']) || !is_array($disk['partitions'])
        || !is_array($devices) || !is_array($mappers)) {
        return null;
    }
    foreach ($disk['partitions'] as $partitionName) {
        $partition = null;
        foreach ($devices as $device) {
            if (isset($device['name']) && $device['name'] === $partitionName) {
                $partition = $device;
                break;
            }
        }
        if ($partition === null || !isset($partition['luks']) || !is_bool($partition['luks'])) return null;
        if ($partition['luks'] !== true) continue;

        $hasMapper = false;
        foreach ($mappers as $mapper) {
            if (!isset($mapper['parents']) || !is_array($mapper['parents'])) {
                return null;
            }
            if (in_array($partitionName, $mapper['parents'], true)) {
                $hasMapper = true;
                break;
            }
        }
        if (!$hasMapper) return true;
    }
    return false;
}

/**
 * Two independent /proc scans reduce the chance of reporting safe while a
 * process is opening or closing a raw device descriptor.
 */
function edm_whole_usb_disk_process_safety($disk, $devices, $mappers,
    $procRoot = '/proc', $devRoot = '/dev')
{
    $locked = edm_whole_usb_disk_has_locked_luks_partition($disk, $devices, $mappers);
    if ($locked === false) {
        return array('required' => false, 'complete' => true, 'in_use' => false);
    }
    if ($locked !== true) {
        return array('required' => true, 'complete' => false, 'in_use' => false);
    }
    $first = edm_whole_usb_disk_process_usage($disk, $procRoot, $devRoot);
    $second = edm_whole_usb_disk_process_usage($disk, $procRoot, $devRoot);
    return array(
        'required' => true,
        'complete' => $first['complete'] && $second['complete'],
        'in_use' => $first['in_use'] || $second['in_use']
    );
}
