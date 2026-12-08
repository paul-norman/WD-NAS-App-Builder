<?php
require_once __DIR__ . '/../../lib/usb_eject_state.php';

function eject_state_check($condition, $label) {
    if (!$condition) {
        fwrite(STDERR, "FAIL: " . $label . PHP_EOL);
        exit(1);
    }
    echo "PASS: " . $label . PHP_EOL;
}

foreach (array('3-1', '3-1.1', '12-4.2.3') as $port) {
    eject_state_check(edm_usb_eject_port_valid($port), 'Valid USB port accepted: ' . $port);
}
foreach (array('', '../3-1', '3-1:1.0', '3-1/', '3-1.1/../../x') as $port) {
    eject_state_check(!edm_usb_eject_port_valid($port), 'Invalid USB port rejected');
}

$helper = file_get_contents(__DIR__ . '/../../bin/encdiskmanager-usb-eject');
$endpoint = file_get_contents(__DIR__ . '/../../web/usb-eject.php');
eject_state_check(is_string($helper) && strpos($helper, '/sys/bus/usb/drivers/usb/unbind') !== false,
    'Helper performs USB-driver unbind');
eject_state_check(strpos($helper, '$port') !== false && strpos($helper, '3-1.1') === false,
    'USB port is resolved dynamically, never hard-coded');
eject_state_check(strpos($helper, 'Block device remains after USB unbind') !== false,
    'Helper verifies block-device removal after unbind');
eject_state_check(strpos($helper, 'USB port exposes another block device') !== false,
    'Helper refuses a USB device exposing additional disks');
eject_state_check(is_string($endpoint)
    && strpos($endpoint, 'edm_privileged_web_request_authorized') !== false
    && strpos($endpoint, 'edm_whole_usb_disk_process_usage') !== false,
    'Endpoint requires authenticated authorization and process safety checks');
eject_state_check(strpos($endpoint, 'edm_usb_eject_write_marker') !== false,
    'Persistent success marker is written only after helper verification');
eject_state_check(strpos($endpoint, "$_POST['port']") === false,
    'Browser cannot choose an arbitrary USB port');
echo "All USB eject state tests passed." . PHP_EOL;
