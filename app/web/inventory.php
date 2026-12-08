<?php
require_once __DIR__ . '/../lib/auth.php';
require_once __DIR__ . '/../lib/registry.php';
require_once __DIR__ . '/../lib/inventory.php';
require_once __DIR__ . '/../lib/inventory_payload.php';
require_once __DIR__ . '/../lib/usb_discovery.php';
require_once __DIR__ . '/../lib/whole_usb_disk_discovery.php';
require_once __DIR__ . '/../lib/whole_usb_disk_stable_candidate.php';
require_once __DIR__ . '/../lib/whole_usb_disk_process_usage.php';
require_once __DIR__ . '/../lib/whole_usb_inventory_group.php';
require_once __DIR__ . '/../lib/usb_eject_state.php';
header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
header('X-Content-Type-Options: nosniff');
try {
    edm_auth_start_session();
    edm_auth_require_login();
    if (!edm_auth_is_https()) {
        http_response_code(403);
        throw new RuntimeException('HTTPS is required.');
    }
    if ($_SERVER['REQUEST_METHOD'] !== 'GET') {
        http_response_code(405);
        throw new RuntimeException('Only GET is supported.');
    }
    $snapshot = edm_discover_usb_inventory();
    if (!is_array($snapshot['sysEntries'])) {
        throw new RuntimeException('Block device discovery failed.');
    }
    $registry = edm_registry_load(edm_auth_data_path() . '/disks.json');
    $rows = edm_inventory_rows($registry['disks'], $snapshot['devices']);
    $result = edm_inventory_payload($rows);
    $whole = edm_discover_whole_usb_disks();
    $grouped = edm_group_usb_inventory($rows, $whole);
    $wholeRows = array();
    $partitionParents = array();
    if ($grouped !== false) {
        $second = edm_discover_whole_usb_disks();
        foreach ($grouped['connected'] as $group) {
            $disk = $group['disk'];
            foreach ($group['partitions'] as $partitionRow) {
                $partitionParents[$partitionRow['device']['name']] = $disk['name'];
            }
            $ready = edm_whole_usb_disk_stable_candidate($whole, $second, $disk['name']) !== false;
            $processSafety = edm_whole_usb_disk_process_safety($disk, $snapshot['devices'], $snapshot['mapperDevices']);
            $lockedLuksCount = 0;
            $allLuksLocked = true;
            foreach ($disk['partitions'] as $partitionName) {
                $partition = null;
                foreach ($snapshot['devices'] as $candidatePartition) {
                    if (isset($candidatePartition['name']) && $candidatePartition['name'] === $partitionName) {
                        $partition = $candidatePartition;
                        break;
                    }
                }
                if ($partition === null || !isset($partition['luks']) || !is_bool($partition['luks'])) {
                    $allLuksLocked = false;
                    continue;
                }
                if (!$partition['luks']) continue;
                $lockedLuksCount++;
                foreach ($snapshot['mapperDevices'] as $mapper) {
                    if (isset($mapper['parents']) && in_array($partitionName, $mapper['parents'], true)) {
                        $allLuksLocked = false;
                    }
                }
            }
            $safeToUnplug = edm_whole_usb_disk_safe_to_unplug($whole, $second, $disk['name'], $processSafety);
            $canEject = $safeToUnplug && $processSafety['complete'] && !$processSafety['in_use']
                && $lockedLuksCount > 0 && $allLuksLocked;
            $wholeRows[] = array(
                'name' => $disk['name'],
                'path' => '/dev/' . $disk['name'],
                'size_bytes' => $disk['size_bytes'],
                'partitions' => $disk['partitions'],
                'mounted' => $disk['mounted'],
                'busy' => $disk['mounted'] || $disk['has_holders'] || $disk['has_slaves'],
                'read_only' => $disk['read_only'],
                'safe_to_unplug' => $safeToUnplug,
                'can_eject' => $canEject,
                'ejected' => false,
                'process_check_required' => $processSafety['required'],
                'process_in_use' => $processSafety['in_use'],
                'process_check_complete' => $processSafety['complete'],
                'can_encrypt' => $ready
            );
        }
    }
    // A verified unbind removes the physical disk from block discovery. Keep
    // its row visible from the root-only marker until that USB port reconnects.
    $ejectedRows = array();
    foreach (edm_usb_eject_read_markers(edm_auth_data_path()) as $marker) {
        $ejectedRows[] = array(
            'name' => $marker['disk_name'],
            'path' => '/dev/' . $marker['disk_name'],
            'size_bytes' => (float)$marker['disk_size_sectors'] * 512,
            'partitions' => array(),
            'mounted' => false,
            'busy' => false,
            'read_only' => false,
            'safe_to_unplug' => true,
            'can_eject' => false,
            'ejected' => true,
            'usb_port' => $marker['port'],
            'process_check_required' => false,
            'process_in_use' => false,
            'process_check_complete' => true,
            'can_encrypt' => false
        );
    }

    // Preserve the original row contract while identifying its parent disk.
    require_once __DIR__ . '/../lib/unlock_key.php';
    require_once __DIR__ . '/../lib/configuration_authorization.php';
    foreach ($result as &$item) {
        $item['can_configure'] = $item['registered'] && is_readable('/proc/self/mountinfo')
            && edm_configuration_available($item['uuid'], $snapshot['devices'], $whole);
        $item['stored_key_available'] = $item['registered'] && $item['store_unlock_key']
            && edm_unlock_key_read(edm_auth_data_path(), $item['uuid']) !== null;
        $deviceName = $item['connection'] === 'connected'
            && strncmp($item['device'], '/dev/', 5) === 0
            ? substr($item['device'], 5) : '';
        $item['parent_disk'] = isset($partitionParents[$deviceName])
            ? $partitionParents[$deviceName] : '';
    }
    unset($item);
    $mappers = array();
    foreach ($snapshot['mapperDevices'] as $mapper) {
        $mappers[] = array(
            'path' => $mapper['path'],
            'parents' => $mapper['parents'],
            'type' => $mapper['type'],
            'uuid' => $mapper['uuid'],
            'mount' => $mapper['mount']
        );
    }
    echo json_encode(array('rows' => $result,
        'mappers' => $mappers,
        'whole_disks' => array_merge($wholeRows, $ejectedRows),
        'whole_disks_complete' => $grouped !== false), JSON_THROW_ON_ERROR);
} catch (Throwable $exception) {
    error_log('EncDiskManager inventory poll failed: ' . $exception->getMessage());
    if (http_response_code() < 400) http_response_code(503);
    echo json_encode(array('error' => 'Inventory temporarily unavailable.'));
}
