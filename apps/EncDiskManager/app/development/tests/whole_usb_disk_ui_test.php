<?php
// Whole USB disks share the inventory table with their partitions.
$source = file_get_contents(__DIR__ . '/../../web/index.php');
if ($source === false) {
    fwrite(STDERR, "FAIL: Cannot read web interface\n");
    exit(1);
}
$checks = array(
    'data-whole-disk=' => 'Physical USB disks have inventory rows',
    'data-parent-disk=' => 'Partitions identify their physical parent',
    'edm_discover_whole_usb_disks()' => 'Whole-disk inventory uses server discovery',
    'whole-disk-preview-button' => 'Whole-disk action remains in the inventory',
    'whole-disk-eject-button' => 'Physical disk has a separate safe eject action',
    'usb-eject.php' => 'Safe eject uses its authenticated endpoint',
    'Ready to eject' => 'Connected disks are not labelled safe before physical detachment',
    'Safe To Eject' => 'Verified eject displays a temporary safe-to-eject status',
    'Date.now() + 10000' => 'Safe-to-eject confirmation is retained for ten seconds',
    'row.dataset.ejectGraceUntil' => 'Live inventory preserves the temporary confirmation row',
    'disk.can_eject' => 'Eject control follows locked and safe disk state',
    'function reconcileWholeDisks(snapshot)' => 'Live refresh updates physical disks',
    'process_check_required' => 'Inventory reports whether a locked disk needs process checks',
    'process_check_complete' => 'Incomplete process checks cannot be treated as safe',
    'updateInventoryPollFrequency(snapshot.whole_disks)' => 'Process usage controls the live polling interval',
    'nextInterval = needsFastPoll ? 2000 : 3000' => 'Busy locked disks are rechecked every two seconds'
);
if (strpos($source, 'edm_usb_eject_read_markers') !== false || strpos($source, 'data-ejected') !== false) {
    fwrite(STDERR, "FAIL: Persistent ejected-disk rows remain in the interface\n");
    exit(1);
}
if (strpos($source, "row.cells[2].textContent = 'USB port ' + disk.usb_port") !== false
    || strpos($source, "row.cells[3].textContent = 'Detached from USB'") !== false) {
    fwrite(STDERR, "FAIL: Stale ejected-disk rendering branch remains in live reconciliation\n");
    exit(1);
}
if (strpos($source, '$inventoryRows = edm_inventory_rows($registry[\'disks\'], $devices);') === false
    || strpos($source, 'Keep every registration in the inventory by LUKS UUID') === false) {
    fwrite(STDERR, "FAIL: Initial inventory does not retain disconnected registrations by UUID\\n");
    exit(1);
}
if (strpos($source, 'return !empty($row[\'attached\']) && is_array($row[\'device\']);') !== false) {
    fwrite(STDERR, "FAIL: Initial inventory still filters out disconnected registrations\\n");
    exit(1);
}
if (strpos($source, 'aria-labelledby="whole-usb-disks-title"') !== false) {
    fwrite(STDERR, "FAIL: Obsolete separate whole-disk section remains\n");
    exit(1);
}
foreach ($checks as $needle => $label) {
    if (strpos($source, $needle) === false) {
        fwrite(STDERR, "FAIL: $label\n");
        exit(1);
    }
    echo "PASS: $label\n";
}
