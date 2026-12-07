<?php
require_once __DIR__ . '/../../lib/whole_usb_disk_process_usage.php';

function process_check($condition, $label) {
    if (!$condition) {
        fwrite(STDERR, "FAIL: " . $label . PHP_EOL);
        exit(1);
    }
    echo "PASS: " . $label . PHP_EOL;
}

$block = array('mode' => 0060000 | 0600, 'rdev' => 2048);
$otherBlock = array('mode' => 0060000 | 0600, 'rdev' => 2049);
$regular = array('mode' => 0100000 | 0600, 'rdev' => 0);
process_check(edm_whole_usb_disk_process_fd_matches($block, array($block)),
    'Open descriptor for the whole disk is detected');
process_check(!edm_whole_usb_disk_process_fd_matches($block, array($otherBlock)),
    'Open descriptor comparison uses exact device identity');
process_check(!edm_whole_usb_disk_process_fd_matches($regular, array($block)),
    'Regular files are not mistaken for block-device descriptors');
process_check(!edm_whole_usb_disk_process_fd_matches(array('mode' => 0020000, 'rdev' => 2048), array($block)),
    'Character devices are not mistaken for block-device descriptors');
process_check(!edm_whole_usb_disk_process_fd_matches(array('mode' => 0060000), array($block)),
    'Malformed descriptor metadata is rejected');

$disk = array('name' => 'sdd', 'partitions' => array('sdd1'));
$devices = array(array('name' => 'sdd1', 'luks' => true));
process_check(edm_whole_usb_disk_has_locked_luks_partition($disk, $devices, array()) === true,
    'LUKS partition without a mapper is locked');
process_check(edm_whole_usb_disk_has_locked_luks_partition($disk, $devices,
    array(array('parents' => array('sdd1')))) === false,
    'LUKS partition with a mapper is not locked');
process_check(edm_whole_usb_disk_has_locked_luks_partition($disk,
    array(array('name' => 'sdd1', 'luks' => false)), array()) === false,
    'Unencrypted disk does not require the locked-disk process check');
process_check(edm_whole_usb_disk_has_locked_luks_partition($disk, $devices,
    array(array('parents' => null))) === null,
    'Incomplete mapper ancestry fails closed');

$unknown = edm_whole_usb_disk_process_safety($disk, $devices, array(),
    '/path/that/does/not/exist', '/path/that/does/not/exist');
process_check($unknown['required'] && !$unknown['complete'] && !$unknown['in_use'],
    'Unavailable process or device inspection remains unsafe');
echo "All locked-disk process usage tests passed." . PHP_EOL;
