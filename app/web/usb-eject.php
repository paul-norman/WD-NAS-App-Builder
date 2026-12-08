<?php
/** Authenticated physical USB eject endpoint. */
require_once __DIR__ . '/../lib/auth.php';
require_once __DIR__ . '/../lib/privileged_web_authorization.php';
require_once __DIR__ . '/../lib/whole_usb_disk_discovery.php';
require_once __DIR__ . '/../lib/whole_disk_identity.php';
require_once __DIR__ . '/../lib/whole_usb_disk_stable_candidate.php';
require_once __DIR__ . '/../lib/whole_usb_disk_process_usage.php';
require_once __DIR__ . '/../lib/usb_discovery.php';
require_once __DIR__ . '/../lib/usb_eject_state.php';

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');

function edm_eject_run_helper($helper, $disk)
{
    $partitionSnapshot = edm_whole_disk_partition_snapshot($disk);
    if ($partitionSnapshot === false) throw new RuntimeException('Partition identity unavailable.');
    $command = '/bin/sh ' . escapeshellarg($helper)
        . ' ' . escapeshellarg($disk['name'])
        . ' ' . escapeshellarg($disk['sysfs_path'])
        . ' ' . escapeshellarg($disk['dev_id'])
        . ' ' . escapeshellarg($disk['size_sectors'])
        . ' ' . escapeshellarg($partitionSnapshot);
    $descriptors = array(
        0 => array('pipe', 'r'),
        1 => array('pipe', 'w'),
        2 => array('file', '/dev/null', 'w')
    );
    $process = proc_open($command, $descriptors, $pipes);
    if (!is_resource($process)) throw new RuntimeException('Could not start safe eject.');
    fclose($pipes[0]);
    $output = stream_get_contents($pipes[1]);
    fclose($pipes[1]);
    $exit = proc_close($process);
    if ($exit !== 0 || !is_string($output)) throw new RuntimeException('USB device detach failed verification.');
    $lines = preg_split('/\\r?\\n/', trim($output));
    if (count($lines) !== 1) throw new RuntimeException('USB detach result is invalid.');
    $fields = explode('|', $lines[0]);
    if (count($fields) !== 6 || !edm_usb_eject_port_valid($fields[0])
        || !preg_match('/^[a-fA-F0-9]{4}$/D', $fields[1])
        || !preg_match('/^[a-fA-F0-9]{4}$/D', $fields[2])
        || strlen($fields[3]) > 512
        || (strlen($fields[3]) % 2) !== 0
        || !preg_match('/^[a-fA-F0-9]*$/D', $fields[3])
        || !preg_match('/^[0-9]+$/D', $fields[4])
        || !preg_match('/^[0-9]+$/D', $fields[5])) {
        throw new RuntimeException('USB detach identity is invalid.');
    }
    return array('port' => $fields[0], 'vid' => $fields[1],
        'pid' => $fields[2], 'serial' => $fields[3],
        'busnum' => $fields[4], 'devnum' => $fields[5]);
}

try {
    edm_auth_start_session();
    $authorized = edm_privileged_web_request_authorized(
        isset($_SERVER['REQUEST_METHOD']) ? $_SERVER['REQUEST_METHOD'] : '',
        edm_auth_is_https(), edm_auth_is_authenticated(),
        isset($_SESSION['csrf_token']) ? $_SESSION['csrf_token'] : null,
        isset($_POST['csrf_token']) ? $_POST['csrf_token'] : null
    );
    if (!$authorized) {
        http_response_code(403);
        echo json_encode(array('ok' => false, 'error' => 'Unauthorized request.'));
        exit;
    }
    $name = isset($_POST['disk']) ? $_POST['disk'] : null;
    if (!is_string($name) || !preg_match('/^sd[a-z]+$/D', $name)) {
        http_response_code(400);
        throw new RuntimeException('Invalid physical disk selection.');
    }

    $first = edm_discover_whole_usb_disks();
    $usb = edm_discover_usb_inventory();
    $second = edm_discover_whole_usb_disks();
    if (!is_array($usb) || !isset($usb['sysEntries'], $usb['devices'], $usb['mapperDevices'])
        || !is_array($usb['sysEntries']) || !is_array($usb['devices'])
        || !is_array($usb['mapperDevices'])) {
        throw new RuntimeException('USB partition inventory is incomplete.');
    }
    if (!edm_whole_usb_disk_stable_candidate($first, $second, $name)) {
        throw new RuntimeException('Disk identity is incomplete or has changed.');
    }
    $disk = null;
    foreach ($second['disks'] as $candidate) if ($candidate['name'] === $name) $disk = $candidate;
    if ($disk === null || !edm_whole_usb_disk_safe_to_unplug($first, $second, $name)) {
        throw new RuntimeException('Disk is mounted, busy, or has incomplete safety checks.');
    }

    $luksCount = 0;
    foreach ($disk['partitions'] as $partitionName) {
        $partition = null;
        foreach ($usb['devices'] as $device) {
            if (isset($device['name']) && $device['name'] === $partitionName) {
                $partition = $device;
                break;
            }
        }
        if ($partition === null || !isset($partition['luks']) || !is_bool($partition['luks'])) {
            throw new RuntimeException('Partition encryption state is incomplete.');
        }
        if ($partition['luks']) $luksCount++;
        foreach ($usb['mapperDevices'] as $mapper) {
            if (isset($mapper['parents']) && in_array($partitionName, $mapper['parents'], true)) {
                throw new RuntimeException('An encrypted layer is still unlocked.');
            }
        }
    }
    if ($luksCount === 0) throw new RuntimeException('No locked encrypted layer was found on this disk.');

    // Process checks run twice against the complete physical device set.
    $processA = edm_whole_usb_disk_process_usage($disk);
    $processB = edm_whole_usb_disk_process_usage($disk);
    if (empty($processA['complete']) || empty($processB['complete'])
        || !empty($processA['in_use']) || !empty($processB['in_use'])) {
        throw new RuntimeException('A process is using the disk or process checks are incomplete.');
    }

    $helper = realpath(__DIR__ . '/../bin/encdiskmanager-usb-eject');
    if ($helper === false || !is_file($helper) || is_link($helper)) {
        throw new RuntimeException('Safe eject helper unavailable.');
    }
    $stat = stat($helper);
    if ($stat === false || $stat['uid'] !== 0 || ($stat['mode'] & 0022) !== 0) {
        throw new RuntimeException('Safe eject helper permissions are unsafe.');
    }
    $usbIdentity = edm_eject_run_helper($helper, $disk);
    edm_usb_eject_write_marker(edm_auth_data_path(), array(
        'port' => $usbIdentity['port'],
        'vid' => $usbIdentity['vid'],
        'pid' => $usbIdentity['pid'],
        'serial' => $usbIdentity['serial'],
        'busnum' => $usbIdentity['busnum'],
        'devnum' => $usbIdentity['devnum'],
        'disk_name' => $disk['name'],
        'disk_size_sectors' => $disk['size_sectors'],
        'partitions' => edm_whole_disk_partition_snapshot($disk),
        'ejected_at' => time()
    ));
    echo json_encode(array('ok' => true));
} catch (Throwable $exception) {
    error_log('EncDiskManager safe eject failed: ' . $exception->getMessage());
    if (http_response_code() < 400) http_response_code(409);
    echo json_encode(array('ok' => false, 'error' => 'Safe eject failed. The disk is not confirmed safe to unplug.'));
}
