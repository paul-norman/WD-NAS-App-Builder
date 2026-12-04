<?php
/** BackupManager stage 1: mounted disk discovery, snapshot listing, per-disk source configuration. */
declare(strict_types=1);
require_once __DIR__ . '/../lib/auth.php';
bm_auth_gate();

function h(string $s): string { return htmlspecialchars($s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }
require_once __DIR__ . '/../lib/storage.php';
require_once __DIR__ . '/../lib/backup.php';
require_once __DIR__ . '/../lib/pruning.php';
require_once __DIR__ . '/../lib/filters.php';
require_once __DIR__ . '/../lib/jobs.php';
// Only the active worker's running pointer can extend Running beyond rsync.
function bm_display_snapshot_status(string $mount, string $name, ?array $job): string {
    if (bm_job_busy($job) && $job['operation'] === 'delete'
        && $job['mount'] === $mount && $job['snapshot'] === $name) {
        return 'Deleting';
    }
    $status = bm_snapshot_status($mount, $name);
    if ($status === 'Error - Incomplete' && bm_job_busy($job)
        && $job['operation'] === 'backup' && $job['mount'] === $mount
        && is_link($mount . '/backup/running')
        && readlink($mount . '/backup/running') === $name
        && trim((string) @file_get_contents($mount . '/backup/' . $name . '/.backupmanager-status')) === 'Running') {
        return 'Running';
    }
    return $status;
}
function bm_backup_row(string $selected, ?string $uuid, array $b, ?array $job, array $pruneCandidates): string {
    ob_start();
    ?><tr data-sort-name="<?=h($b['name'])?>"><td><code><?=h($b['name'])?></code></td><td><?=h($b['date'])?></td><td class="backup-status" data-snapshot="<?=h($b['name'])?>"><?php $status = bm_display_snapshot_status($selected, $b['name'], $job); if (strpos($status, 'Error') === 0): ?><a href="?disk=<?=rawurlencode($selected)?>&amp;action=view-log&amp;snapshot=<?=rawurlencode($b['name'])?>"><?=h($status)?></a><?php else: ?><?=h($status)?><?php endif; ?></td><td><form method="post" class="delete-form" data-snapshot="<?=h($b['name'])?>"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="delete"><input type="hidden" name="snapshot" value="<?=h($b['name'])?>"><label class="small" aria-label="Confirm deletion"><input type="checkbox" name="confirm_delete" value="yes" autocomplete="off"></label> <button type="submit" class="delete" disabled><span class="spinner" aria-hidden="true"></span><span class="delete-label">Delete</span></button></form></td><td><?php if (in_array($b['name'], $pruneCandidates, true)): ?><span class="warn" title="Would be deleted by Prune now using saved rules">✓</span><?php endif; ?></td></tr><?php
    return ob_get_clean();
}
$disks = mounts();
$selected = (string) ($_POST['disk'] ?? $_GET['disk'] ?? '');
$submittedUuid = $_POST['filesystem_uuid'] ?? null;
$invalidDestination = $_SERVER['REQUEST_METHOD'] === 'POST' && (
    !isset($disks[$selected]) || !is_string($submittedUuid) || $submittedUuid === ''
    || diskUuid($disks[$selected]['device']) !== $submittedUuid
);
if (!isset($disks[$selected])) {
    $selected = $_SERVER['REQUEST_METHOD'] === 'POST' ? '' : (count($disks) ? key($disks) : '');
}
if (($_GET['action'] ?? '') === 'backup-status') {
    header('Content-Type: application/json; charset=utf-8');
    header('Cache-Control: no-store');
    $statusUuid = $selected !== '' ? diskUuid($disks[$selected]['device']) : null;
    $job = $statusUuid !== null ? bm_job_status($statusUuid) : null;
    $rows = [];
    $candidates = [];
    if ($selected !== '' && $statusUuid !== null) {
        $statusConfig = readConfig($selected);
        if ($statusConfig !== null && ($statusConfig['filesystem_uuid'] ?? '') === $statusUuid) {
            try { $candidates = bm_pruning_plan($selected, $statusConfig['pruning']['rules'] ?? bm_pruning_defaults()); }
            catch (Throwable $e) { $candidates = []; }
        }
        foreach (snapshots($selected) as $b) {
            $rows[$b['name']] = bm_backup_row($selected, $statusUuid, $b, $job, $candidates);
        }
    }
    echo json_encode(['rows' => $rows, 'uuid' => $statusUuid, 'pruneAllowed' => (bool) $candidates, 'job' => $job, 'running' => $selected !== '' && bm_backup_running($selected),
        'snapshot' => $selected !== '' ? bm_running_snapshot($selected) : null,
        'statuses' => $selected !== '' ? array_reduce(snapshots($selected), static function ($out, $b) use ($selected, $job) { $out[$b['name']] = bm_display_snapshot_status($selected, $b['name'], $job); return $out; }, []) : [],
        'free' => $selected !== '' && disk_free_space($selected) !== false ? bmSize((float) disk_free_space($selected)) : 'Unavailable']);
    exit;
}
// Display or download the rsync log associated with one snapshot.
if (($_GET['action'] ?? '') === 'view-log' || ($_GET['action'] ?? '') === 'download-log') {
    $snapshot = (string) ($_GET['snapshot'] ?? '');
    $download = $_GET['action'] === 'download-log';
    $validName = preg_match('/^backup_([0-9]{8}_[0-9]{6})$/D', $snapshot, $matches);
    $root = $selected . '/backup';
    $snapshotDir = $root . '/' . $snapshot;
    $logDir = $selected . '/log';
    $log = $validName ? $logDir . '/rsync_timemachine_' . $matches[1] . '.log' : '';
    if ($selected === '' || !$validName || is_link($root) || !is_dir($root)
        || is_link($snapshotDir) || !is_dir($snapshotDir)
        || is_link($logDir) || !is_dir($logDir)
        || $log === '' || is_link($log) || !is_file($log)) {
        http_response_code(404);
        $log = '';
    }
    if ($download && $log !== '') {
        header('Content-Type: text/plain; charset=utf-8');
        header('Content-Disposition: attachment; filename="' . basename($log) . '"');
        header('X-Content-Type-Options: nosniff');
        readfile($log);
        exit;
    }
    header('Content-Type: text/html; charset=utf-8');
    header('Cache-Control: no-store');
    $back = '?disk=' . rawurlencode($selected);
    $downloadUrl = '?disk=' . rawurlencode($selected) . '&action=download-log&snapshot=' . rawurlencode($snapshot);
    echo '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Backup log - BackupManager</title><style>body{font:15px system-ui,sans-serif;background:#f5f7fa;color:#1d2939;margin:0}main{max-width:1100px;margin:35px auto;padding:0 18px}.panel{background:white;border:1px solid #e0e5ec;border-radius:12px;padding:22px}a.button{display:inline-block;background:#165caa;color:white;text-decoration:none;padding:10px 14px;border-radius:7px;margin:0 12px 15px 0}pre{white-space:pre-wrap;overflow-wrap:anywhere;font:12px monospace;background:#f8fafc;padding:15px;border:1px solid #e0e5ec;border-radius:7px}</style></head><body><main><h1>Backup log</h1><p>' . h($snapshot) . '</p><a class="button" href="' . h($back) . '">Back to backups</a>';
    if ($log !== '') {
        echo '<a class="button" href="' . h($downloadUrl) . '">Download log</a><section class="panel"><pre>';
        $handle = fopen($log, 'rb');
        if ($handle !== false) {
            while (!feof($handle)) {
                echo h((string) fread($handle, 65536));
            }
            fclose($handle);
        }
        echo '</pre></section>';
    } else {
        echo '<section class="panel"><p>No log is available for this snapshot.</p></section>';
    }
    echo '</main></body></html>';
    exit;
}
$available = sources();
$message = ''; $error = $invalidDestination ? 'The requested destination disk is unavailable or has changed. No operation was performed.' : '';
$configurationLock = null;
if ($_SERVER['REQUEST_METHOD'] === 'POST'
    && !$invalidDestination
    && hash_equals($_SESSION['bm_csrf'], (string)($_POST['csrf'] ?? ''))
    && in_array($_POST['action'] ?? '', ['save', 'save-pruning', 'backfill'], true)) {
    try {
        $destinationUuid = isset($disks[$selected]) ? diskUuid($disks[$selected]['device']) : null;
        if ($destinationUuid === null || $destinationUuid !== $submittedUuid) throw new RuntimeException('Destination filesystem has changed.');
        $configurationLock = bm_job_lock($destinationUuid);
        if ($configurationLock === null) throw new RuntimeException('A destination operation is already running.');
        $state = bm_job_read($destinationUuid);
        if (($state['status'] ?? '') === 'queued' && time() - (int) ($state['queued'] ?? 0) < 30) {
            throw new RuntimeException('A destination operation is already starting.');
        }
        if (bm_backup_running($selected)) throw new RuntimeException('A backup is already running.');
        $recovered = bm_job_reconcile($destinationUuid);
        if (!empty($recovered['recovery_pending'])) throw new RuntimeException('Interrupted backup recovery is pending.');
    } catch (Throwable $e) {
        $error = $e->getMessage();
    }
}
try {
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    if (!hash_equals($_SESSION['bm_csrf'], (string)($_POST['csrf'] ?? ''))) { http_response_code(403); $error='Invalid request token.'; }
    elseif ($error !== '') { /* Reject conflicting configuration changes. */ }
    elseif (($_POST['action'] ?? '') === 'save-pruning' && isset($disks[$selected])) {
        try {
            $config = readConfig($selected);
            if ($config === null || diskUuid($disks[$selected]['device']) !== ($config['filesystem_uuid'] ?? '')) throw new RuntimeException('Save a valid disk configuration first.');
            $rows = [];
            foreach (($_POST['rules'] ?? []) as $row) $rows[] = $row;
            $config['pruning'] = ['enabled'=>isset($_POST['pruning_enabled']), 'rules'=>bm_pruning_validate($rows)];
            $file = configPath($selected);
            $tmp = tempnam(dirname($file), '.pruning-');
            if ($tmp === false || file_put_contents($tmp, json_encode($config, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES) . "\n", LOCK_EX) === false || !rename($tmp, $file)) {
                if ($tmp !== false) @unlink($tmp);
                throw new RuntimeException('Could not save pruning settings.');
            }
            $message = 'Pruning settings saved.';
        } catch (Throwable $e) { $error = $e->getMessage(); }
    }
    elseif (($_POST['action'] ?? '') === 'prune-now' && isset($disks[$selected])) {
        try {
            $config = readConfig($selected);
            if ($config === null || diskUuid($disks[$selected]['device']) !== ($config['filesystem_uuid'] ?? '')) throw new RuntimeException('Invalid destination configuration.');
            if (($_POST['confirm_prune'] ?? '') !== 'yes') throw new RuntimeException('Confirm pruning before deleting snapshots.');
            $rules = bm_pruning_validate($config['pruning']['rules'] ?? bm_pruning_defaults());
            bm_job_submit($submittedUuid, $selected, 'prune');
            $message = 'Pruning requested.';
        } catch (Throwable $e) { $error = $e->getMessage(); }
    }
    elseif (($_POST['action'] ?? '') === 'backfill' && isset($disks[$selected])) {
        if (($_POST['confirm_backfill'] ?? '') !== 'yes') {
            $error = 'Tick the confirmation checkbox before marking existing backups.';
        } else {
            try {
                $config = readConfig($selected);
                $uuid = diskUuid($disks[$selected]['device']);
                if ($config === null || $uuid === null || ($config['filesystem_uuid'] ?? '') !== $uuid) {
                    throw new RuntimeException('Save a valid configuration for this disk first.');
                }
                $names = array_column(snapshots($selected), 'name');
                $count = bm_backfill_snapshots($selected, $names);
                $message = 'Marked ' . $count . ' existing backup(s) as Complete.';
            } catch (Throwable $e) {
                $error = $e->getMessage();
            }
        }
    }
    elseif (($_POST['action'] ?? '') === 'delete' && isset($disks[$selected])) {
        $snapshot = (string) ($_POST['snapshot'] ?? '');
        if (($_POST['confirm_delete'] ?? '') !== 'yes') {
            $error = 'Tick the confirmation checkbox before deleting.';
        } else try {
            if (!in_array($snapshot, array_column(snapshots($selected), 'name'), true)) throw new RuntimeException('Invalid backup directory.');
            $destinationUuid = diskUuid($disks[$selected]['device']);
            if ($destinationUuid === null || $destinationUuid !== $submittedUuid) throw new RuntimeException('Destination filesystem has changed.');
            bm_job_submit($submittedUuid, $selected, 'delete', $snapshot);
            $message = 'Deletion requested: ' . $snapshot;
        } catch (Throwable $e) {
            $error = $e->getMessage();
        }
    }
    elseif (($_POST['action'] ?? '') === 'stop' && isset($disks[$selected])) {
        try {
            $destinationUuid = diskUuid($disks[$selected]['device']);
            if ($destinationUuid === null || $destinationUuid !== $submittedUuid) throw new RuntimeException('Destination filesystem has changed.');
            $state = bm_job_read($destinationUuid);
            if (bm_job_busy($state)) {
                $message = bm_job_request_stop($destinationUuid, $selected) ? 'Backup stop requested.' : 'This operation cannot be stopped.';
            } else {
                $stopped = bm_stop_backup($selected);
                $message = $stopped ? 'Backup stop requested.' : 'No running backup found.';
            }
        } catch (Throwable $e) { $error = $e->getMessage(); }
    }
    elseif (($_POST['action'] ?? '') === 'save' && isset($disks[$selected])) {
        try { $filters = bm_validate_filters($_POST['filters'] ?? []); }
        catch (Throwable $e) { $error = $e->getMessage(); }
        $requested = $_POST['sources'] ?? [];
        if (!is_array($requested)) $requested = [];
        $requested = array_values(array_unique(array_filter($requested, 'is_string')));
        if (!$requested || array_diff($requested, array_keys($available))) $error = 'Select at least one available share.';
        elseif ($error === '') {
            $uuid = diskUuid($disks[$selected]['device']);
            if ($uuid === null) $error = 'Cannot identify the destination filesystem UUID.';
            else {
                $folder = $selected . '/' . CONFIG_DIR;
                if (is_link($folder) || (file_exists($folder) && !is_dir($folder))) $error='Unsafe configuration directory.';
                elseif ((!is_dir($folder) && !@mkdir($folder, 0700)) || !is_dir($folder)) $error='Cannot create configuration directory.';
                else {
                    $payload = json_encode(['version'=>1,'filesystem_uuid'=>$uuid,'sources'=>$requested,'filters'=>$filters,'pruning'=>(readConfig($selected)['pruning'] ?? ['enabled'=>false,'rules'=>bm_pruning_defaults()])], JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
                    $tmp = @tempnam($folder, '.config-');
                    if ($tmp === false || @file_put_contents($tmp, $payload . "\n", LOCK_EX) === false || !@chmod($tmp, 0600) || !@rename($tmp, configPath($selected))) {
                        if ($tmp !== false) @unlink($tmp);
                        $error='Could not save configuration.';
                    } else $message='Configuration saved for this disk.';
                }
            }
        }
    }
 }
} finally {
    if (is_resource($configurationLock)) {
        flock($configurationLock, LOCK_UN);
        fclose($configurationLock);
    }
}
$config = $selected !== '' ? readConfig($selected) : null;
$uuid = $selected !== '' ? diskUuid($disks[$selected]['device']) : null;
$valid = $config !== null && $uuid !== null && ($config['filesystem_uuid'] ?? '') === $uuid && count($config['sources']) > 0 && count(array_intersect($config['sources'], array_keys($available))) > 0 && count(array_diff($config['sources'], array_keys($available))) === 0;
if ($_SERVER['REQUEST_METHOD'] === 'POST' && ($_POST['action'] ?? '') === 'backup' && $error === '') {
    if (!$valid || $selected === '') {
        $error = 'A valid USB destination configuration is required.';
    } else {
        try {
            bm_job_submit($submittedUuid, $selected, 'backup');
            $message = 'Backup requested.';
        } catch (Throwable $e) {
            if ($e->getMessage() === 'Another backup is already running.') {
                $message = 'Backup is already in progress.';
            } else {
                $error = $e->getMessage();
            }
        }
    }
}
// Select an available disk for display only, after rejecting the invalid POST.
if ($invalidDestination && $disks) {
    $selected = key($disks);
    $config = readConfig($selected);
    $uuid = diskUuid($disks[$selected]['device']);
    $valid = $config !== null && $uuid !== null && ($config['filesystem_uuid'] ?? '') === $uuid
        && !empty($config['sources']) && !array_diff($config['sources'], array_keys($available));
}
$checked = $config['sources'] ?? [];
$backups = $selected !== '' ? snapshots($selected) : [];
$job = $uuid !== null ? bm_job_status($uuid) : null;
$busy = bm_job_busy($job);
$running = $selected !== '' && bm_backup_running($selected);
$backupActive = ($running || ($busy && $job['operation'] === 'backup')) && empty($job['finalising']);
if (!$busy && $job !== null && $message === '' && $error === '') {
    if ($job['status'] === 'complete') $message = $job['message'];
    elseif (in_array($job['status'], ['error', 'interrupted'], true)) $error = $job['message'];
}
$runningSnapshot = $running ? bm_running_snapshot($selected) : null;
$activeTab = in_array($_GET['tab'] ?? '', ['backups','configuration','pruning'], true) ? $_GET['tab'] : 'backups';
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    $action = $_POST['action'] ?? '';
    if ($action === 'save' || $action === 'backfill') $activeTab = 'configuration';
    if ($action === 'save-pruning' || $action === 'prune-now') $activeTab = 'pruning';
}
$pruning = $config['pruning'] ?? ['enabled'=>false,'rules'=>bm_pruning_defaults()];
$pruneRules = $pruning['rules'];
$pruneCandidates = [];
$prunePreviewError = '';
if ($selected !== '' && $config !== null && $uuid !== null && ($config['filesystem_uuid'] ?? '') === $uuid) {
    try { $pruneCandidates = bm_pruning_plan($selected, $pruneRules); }
    catch (Throwable $e) { $prunePreviewError = 'Pruning preview unavailable: ' . $e->getMessage(); }
}
?><!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Backup Manager</title>
<style>body{font:15px system-ui,sans-serif;background:#f5f7fa;color:#1d2939;margin:0}main{max-width:950px;margin:35px auto;padding:0 18px}header{display:flex;align-items:center;justify-content:space-between;flex-wrap:wrap;gap:12px}.brand{display:flex;align-items:center;gap:12px}.brand h1{margin:0}.account-actions{display:flex;align-items:center;gap:8px}h1{font-size:26px}h2{font-size:19px;margin-top:0}.panel{background:white;border:1px solid #e0e5ec;border-radius:12px;padding:22px;margin:18px 0}select,button{font:inherit;padding:9px 12px;border-radius:7px;border:1px solid #b8c1cc}select{width:100%;max-width:650px}button{background:#165caa;color:white;border-color:#165caa;cursor:pointer}form.backup-actions{display:inline-block;margin:0}#stop-form{display:inline-block;margin:0 0 0 10px}#stop-form[hidden]{display:none}form.delete-form{display:inline}button.delete{background:#b42318;border-color:#b42318;padding:6px 11px}button.delete:disabled{background:#d5d9df;border-color:#d5d9df}button.stop{background:#b42318;border-color:#b42318;margin-left:10px}button.stop:disabled{background:#d5d9df;border-color:#d5d9df}button:disabled{background:#d5d9df;border-color:#d5d9df;color:#697586;cursor:not-allowed}.spinner{display:none;width:15px;height:15px;border:2px solid currentColor;border-right-color:transparent;border-radius:50%;vertical-align:-3px;margin-right:8px;animation:bm-spin .7s linear infinite}button.is-running .spinner{display:inline-block}@keyframes bm-spin{to{transform:rotate(360deg)}}@media(prefers-reduced-motion:reduce){.spinner{animation-duration:2s}}.muted{color:#667085}.warn{color:#a15c00}.good{color:#167047}.error{color:#b42318}table{border-collapse:collapse;width:100%}th,td{text-align:left;border-bottom:1px solid #e7eaf0;padding:11px 8px}th{color:#667085}.sort-heading{background:none;border:0;color:inherit;font-weight:inherit;padding:0;cursor:pointer;text-align:left}.sort-heading:hover{text-decoration:underline}.sort-heading:focus-visible{outline:2px solid #165caa;outline-offset:4px}.sort-arrow{font-size:11px;margin-left:4px}label.share{display:flex;gap:12px;align-items:center;padding:10px;border-bottom:1px solid #eee}code{font-size:12px;overflow-wrap:anywhere}.small{font-size:13px}.backup-controls{margin-top:18px}.tabs{display:flex;gap:0;margin-top:20px;border-bottom:1px solid #d0d5dd}.tabs .tab{background:transparent;color:#667085;border:0;border-bottom:3px solid transparent;border-radius:0;padding:12px 18px;margin-bottom:-1px;font-weight:600}.tabs .tab:hover{color:#165caa;background:#f0f4f9}.tabs .tab.active{background:transparent;color:#165caa;border-bottom-color:#165caa}.tabs .tab:focus-visible{outline:2px solid #165caa;outline-offset:-2px}.tab-panel{margin-top:0;border-top:0;border-radius:0 0 12px 12px}.tab-panel[hidden]{display:none}#filters-table input[type=text]{width:100%;box-sizing:border-box;font:inherit;padding:8px;border:1px solid #b8c1cc;border-radius:6px}#filters-table select{width:auto;max-width:150px;padding:7px}#filters-table .remove-filter{background:#667085;border-color:#667085;padding:6px 9px}#pruning-table input[type=number]{width:65px;padding:7px}#pruning-table select{width:auto;max-width:160px;padding:7px}#pruning-table th,#pruning-table td{padding:9px 5px}#pruning-table .remove-rule{background:#667085;border-color:#667085;padding:6px 9px}</style></head><body><main><header><div class="brand"><img src="logo.svg" alt="" width="48" height="48"><div><h1>Backup Manager</h1><span class="muted">WD My Cloud OS5</span></div></div><div class="account-actions"><form method="get"><input type="hidden" name="account" value="password"><button type="submit">Change Password</button></form><form method="post" action="?"><input type="hidden" name="bm_auth_action" value="logout"><input type="hidden" name="bm_auth_csrf" value="<?=h($_SESSION['bm_csrf'])?>"><button type="submit">Sign Out</button></form></div></header>
<p id="job-status" role="status" class="muted"></p>
<?php if ($message): ?><p class="good"><?=h($message)?></p><?php endif; ?><?php if ($error): ?><p class="error"><?=h($error)?></p><?php endif; ?>
<section class="panel"><h2>Destination disk</h2><?php if (!$disks): ?><p class="warn">No mounted USB ext4 destination disks detected.</p><?php else: ?><form method="get"><select name="disk" onchange="this.form.submit()" aria-label="Destination disk"><?php foreach ($disks as $path=>$disk): ?><option value="<?=h($path)?>" <?=$path===$selected?'selected':''?>><?=h($path)?></option><?php endforeach; ?></select><noscript><button>Choose disk</button></noscript></form><p class="small muted">Available space: <span id="disk-free"><?=h(disk_free_space($selected) !== false ? bmSize((float) disk_free_space($selected)) : 'Unavailable')?></span> / <?=h(disk_total_space($selected) !== false ? bmSize((float) disk_total_space($selected)) : 'Unavailable')?> total</p><p class="small muted">Device mapper: <?=h($disks[$selected]['device'] ?? 'Unavailable')?></p><p class="small muted">Filesystem UUID: <?=h($uuid ?? 'Unavailable')?></p><div class="backup-controls"><?php if (!$valid): ?><p class="warn">No valid backup configuration for this disk. Backups are disabled until you save a valid selection.</p><?php endif; ?><?php if ($valid): ?><form method="post" id="backup-form" class="backup-actions"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="backup"><button type="submit" id="backup-button" <?=$running?'disabled class="is-running" aria-busy="true"':''?>><span class="spinner" aria-hidden="true"></span><span id="backup-button-label"><?=$running?'Backup running…':'Start backup'?></span></button></form><?php else: ?><button disabled>Start backup</button><?php endif; ?><form method="post" id="stop-form" <?=$backupActive?'':'hidden'?>><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="stop"><button class="stop" id="stop-button" type="submit"><span class="spinner" aria-hidden="true"></span><span id="stop-button-label">Stop backup</span></button></form></div><?php endif; ?></section>
<?php if ($selected !== ''): ?><nav class="tabs" role="tablist" aria-label="BackupManager sections"><button type="button" class="tab<?=$activeTab==='backups'?' active':''?>" role="tab" id="tab-backups" aria-controls="panel-backups" aria-selected="<?=$activeTab==='backups'?'true':'false'?>">Available backups</button><button type="button" class="tab<?=$activeTab==='configuration'?' active':''?>" role="tab" id="tab-configuration" aria-controls="panel-configuration" aria-selected="<?=$activeTab==='configuration'?'true':'false'?>">Configuration</button><button type="button" class="tab<?=$activeTab==='pruning'?' active':''?>" role="tab" id="tab-pruning" aria-controls="panel-pruning" aria-selected="<?=$activeTab==='pruning'?'true':'false'?>">Pruning</button></nav>
<section class="panel tab-panel" id="panel-backups" role="tabpanel" aria-labelledby="tab-backups" <?=$activeTab==='backups'?'':'hidden'?>><h2 id="backups-count">Available backups (<?=count($backups)?>)</h2><p class="small muted">A tick in Prune marks a backup that would be deleted by Prune now using saved rules.</p><?php if ($prunePreviewError !== ''): ?><p class="warn"><?=h($prunePreviewError)?></p><?php endif; ?><table id="backups-table"><thead><tr><th aria-sort="descending"><button type="button" class="sort-heading" data-column="0">Backup directory <span class="sort-arrow" aria-hidden="true">▼</span></button></th><th><button type="button" class="sort-heading" data-column="1">Date and time (NAS local) <span class="sort-arrow" aria-hidden="true"></span></button></th><th><button type="button" class="sort-heading" data-column="2">Status <span class="sort-arrow" aria-hidden="true"></span></button></th><th>Action</th><th>Prune</th></tr></thead><tbody><?php foreach ($backups as $b) echo bm_backup_row($selected, $uuid, $b, $job, $pruneCandidates); ?><?php if (!$backups): ?><tr><td colspan="5" class="muted">No backups found on this disk.</td></tr><?php endif; ?></tbody></table></section>
<section class="panel tab-panel" id="panel-configuration" role="tabpanel" aria-labelledby="tab-configuration" <?=$activeTab==='configuration'?'':'hidden'?>><h2>Configuration — backup sources</h2><p class="muted">Select shares to backup. Settings are saved on this destination disk. Backups are incremental.</p><form method="post"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="save"><?php foreach ($available as $name=>$path): ?><label class="share"><input type="checkbox" name="sources[]" value="<?=h($name)?>" <?=in_array($name,$checked,true)?'checked':''?>><strong><?=h($name)?></strong><code class="muted"><?=h($path)?></code></label><?php endforeach; ?><?php if (!$available): ?><p class="warn">No eligible shares detected.</p><?php endif; ?>
<h3>Rsync include / exclude rules</h3><p class="muted">Rules are applied in table order. Choose Global to apply a rule to every share, or choose an individual share. Removing all rows means no filters.</p>
<?php $filterRows = $config['filters'] ?? bm_default_filters(); ?>
<table id="filters-table"><thead><tr><th>Action</th><th>Pattern</th><th>Scope</th><th></th></tr></thead><tbody>
<?php foreach ($filterRows as $i=>$filter): ?><tr><td><select name="filters[<?=$i?>][type]"><option value="exclude" <?=$filter['type']==='exclude'?'selected':''?>>Exclude</option><option value="include" <?=$filter['type']==='include'?'selected':''?>>Include</option></select></td><td><input type="text" name="filters[<?=$i?>][pattern]" value="<?=h($filter['pattern'])?>" maxlength="512" required></td><td><select name="filters[<?=$i?>][share]"><option value="*" <?=$filter['share']==='*'?'selected':''?>>Global</option><?php foreach ($available as $shareName=>$sharePath): ?><option value="<?=h($shareName)?>" <?=$filter['share']===$shareName?'selected':''?>><?=h($shareName)?></option><?php endforeach; ?></select></td><td><button type="button" class="remove-filter">Remove</button></td></tr><?php endforeach; ?>
</tbody></table><p><button type="button" id="add-filter">Add rule</button></p>
<p><button data-job-control data-unavailable="<?=!$available?'yes':'no'?>" <?=(!$available || $busy || $running)?'disabled':''?>>Save configuration</button></p></form><?php $unmarked = array_filter($backups, static function ($b) use ($selected) { $file = $selected . '/backup/' . $b['name'] . '/.backupmanager-status'; return !file_exists($file) && !is_link($file); }); if ($unmarked): ?><hr><h3>Import existing backups</h3><p class="muted"><?=count($unmarked)?> existing backup(s) have no status marker. If you know they completed successfully, you can mark them as Complete. Backup data will not be changed.</p><form method="post"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="backfill"><label><input type="checkbox" name="confirm_backfill" value="yes" required> I confirm these backups completed successfully</label><p><button type="submit" data-job-control <?=$busy || $running?'disabled':''?>>Mark existing backups as Complete</button></p></form><?php endif; ?></section>
<section class="panel tab-panel" id="panel-pruning" role="tabpanel" aria-labelledby="tab-pruning" <?=$activeTab==='pruning'?'':'hidden'?>><h2>Pruning</h2>
<p class="muted">Rules are evaluated in order. Keep 0 means keep every backup in that interval. The earliest backups in each calendar interval are retained. The newest successful backup and current snapshot are always protected.</p>

<form method="post" id="pruning-form"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="save-pruning">
<label><input type="checkbox" name="pruning_enabled" value="1" <?=!empty($pruning['enabled'])?'checked':''?>> Automatically prune after a successful backup</label>
<table id="pruning-table"><thead><tr><th>Keep backups</th><th>Per interval</th><th>For previous</th><th>Time period</th><th></th></tr></thead><tbody>
<?php foreach ($pruneRules as $i=>$rule): ?><tr><td><input type="number" min="0" max="100" name="rules[<?=$i?>][keep]" value="<?=h((string)$rule['keep'])?>" required></td><td><select name="rules[<?=$i?>][unit]"><?php foreach (['day'=>'Day','week'=>'Week','month'=>'Month','six_months'=>'6 months','year'=>'Year'] as $v=>$label): ?><option value="<?=$v?>" <?=$rule['unit']===$v?'selected':''?>><?=$label?></option><?php endforeach; ?></select></td><td><input type="number" min="1" max="100" name="rules[<?=$i?>][period]" value="<?=h((string)$rule['period'])?>" required></td><td><select name="rules[<?=$i?>][span]"><?php foreach (['day'=>'Days','week'=>'Weeks','month'=>'Months','year'=>'Years'] as $v=>$label): ?><option value="<?=$v?>" <?=$rule['span']===$v?'selected':''?>><?=$label?></option><?php endforeach; ?></select></td><td><button type="button" class="remove-rule">Remove</button></td></tr><?php endforeach; ?>
</tbody></table><p><button type="button" id="add-rule">Add rule</button> <button type="submit" data-job-control <?=$busy || $running?'disabled':''?>>Save pruning rules</button></p></form>

<h3>Pruning preview</h3><?php if ($prunePreviewError !== ''): ?><p class="warn"><?=h($prunePreviewError)?></p><?php endif; ?><p><?=count($pruneCandidates)?> backup(s) would be deleted using the saved rules.</p>
<?php if ($pruneCandidates): ?><details><summary>Show backups eligible for deletion</summary><ul><?php foreach ($pruneCandidates as $candidate): ?><li><code><?=h($candidate)?></code></li><?php endforeach; ?></ul></details><?php endif; ?>
<form method="post" id="prune-now-form"><input type="hidden" name="csrf" value="<?=h($_SESSION['bm_csrf'])?>"><input type="hidden" name="disk" value="<?=h($selected)?>"><input type="hidden" name="filesystem_uuid" value="<?=h($uuid ?? '')?>"><input type="hidden" name="action" value="prune-now"><label><input type="checkbox" name="confirm_prune" value="yes" required> Confirm deletion of backups in preview</label><p><button type="submit" id="prune-now-button" <?=$running || !$pruneCandidates?'disabled':''?>><span class="spinner" aria-hidden="true"></span><span id="prune-now-label">Prune now</span></button></p></form>
<?php endif; ?>
</main><script>
(function () {
    var form = document.getElementById('backup-form');
    var button = document.getElementById('backup-button');
    var label = document.getElementById('backup-button-label');
    var stopButton = document.getElementById('stop-button');
    var stopForm = document.getElementById('stop-form');
    var stopRequested = <?=json_encode($backupActive && $message === 'Backup stop requested.')?>;
    var pruneForm = document.getElementById('prune-now-form');
    var pruneButton = document.getElementById('prune-now-button');
    if (pruneForm && pruneButton) {
        pruneForm.addEventListener('submit', function (event) {
            if (pruneButton.disabled) { event.preventDefault(); return; }
            pruneButton.disabled = true;
            pruneButton.classList.add('is-running');
            pruneButton.setAttribute('aria-busy', 'true');
            document.getElementById('prune-now-label').textContent = 'Pruning...';
        });
    }
    var tabs = document.querySelectorAll('.tab');
    tabs.forEach(function (tab) {
        tab.addEventListener('click', function () {
            tabs.forEach(function (item) {
                var active = item === tab;
                item.classList.toggle('active', active);
                item.setAttribute('aria-selected', active ? 'true' : 'false');
                document.getElementById(item.getAttribute('aria-controls')).hidden = !active;
            });
        });
    });

    var filtersTable = document.getElementById('filters-table');
    var addFilter = document.getElementById('add-filter');
    if (filtersTable && addFilter) {
        function renumberFilters() {
            Array.prototype.forEach.call(filtersTable.tBodies[0].rows, function (row, i) {
                row.querySelectorAll('[name]').forEach(function (input) {
                    input.name = input.name.replace(/filters\\[\\d+\\]/, 'filters[' + i + ']');
                });
            });
        }
        addFilter.addEventListener('click', function () {
            var rows = filtersTable.tBodies[0].rows;
            if (rows.length >= 100) return;
            var row;
            if (rows.length) {
                row = rows[rows.length - 1].cloneNode(true);
            } else {
                row = document.createElement('tr');
                row.innerHTML = '<td><select name="filters[0][type]"><option value="exclude">Exclude</option><option value="include">Include</option></select></td><td><input type="text" name="filters[0][pattern]" maxlength="512" required></td><td><select name="filters[0][share]"><option value="*">Global</option></select></td><td><button type="button" class="remove-filter">Remove</button></td>';
                var shareSelect = row.querySelector('select[name$="[share]"]');
                var existing = filtersTable.querySelector('select[name$="[share]"]');
                if (existing) shareSelect.innerHTML = existing.innerHTML;
                else {
                    var shareNames = <?=json_encode(array_keys($available), JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT)?>;
                    shareNames.forEach(function (name) {
                        var option = document.createElement('option');
                        option.value = name;
                        option.textContent = name;
                        shareSelect.appendChild(option);
                    });
                }
            }
            row.querySelector('select').value = 'exclude';
            row.querySelector('input').value = '';
            row.querySelectorAll('select')[1].value = '*';
            filtersTable.tBodies[0].appendChild(row);
            renumberFilters();
        });
        filtersTable.addEventListener('click', function (event) {
            if (event.target.classList.contains('remove-filter')) {
                event.target.closest('tr').remove();
                renumberFilters();
            }
        });
    }
    var pruningTable = document.getElementById('pruning-table');
    var addRule = document.getElementById('add-rule');
    if (pruningTable && addRule) {
        function renumberRules() {
            Array.prototype.forEach.call(pruningTable.tBodies[0].rows, function (row, i) {
                row.querySelectorAll('[name]').forEach(function (input) {
                    input.name = input.name.replace(/rules\\[\\d+\\]/, 'rules[' + i + ']');
                });
            });
        }
        addRule.addEventListener('click', function () {
            var rows = pruningTable.tBodies[0].rows;
            if (!rows.length || rows.length >= 20) return;
            var copy = rows[rows.length - 1].cloneNode(true);
            copy.querySelectorAll('input[type=number]').forEach(function (input) { input.value = 1; });
            pruningTable.tBodies[0].appendChild(copy);
            renumberRules();
        });
        pruningTable.addEventListener('click', function (event) {
            if (event.target.classList.contains('remove-rule')) {
                event.target.closest('tr').remove();
                renumberRules();
            }
        });
    }
    var table = document.getElementById('backups-table');
    if (table) {
        var sortColumn = 0;
        var sortAscending = false;
        table.querySelectorAll('.sort-heading').forEach(function (heading) {
            heading.addEventListener('click', function () {
                var column = Number(heading.getAttribute('data-column'));
                sortAscending = column === sortColumn ? !sortAscending : column === 2;
                sortColumn = column;
                sortBackups();
                table.querySelectorAll('th').forEach(function (th) { th.removeAttribute('aria-sort'); });
                heading.closest('th').setAttribute('aria-sort', sortAscending ? 'ascending' : 'descending');
                table.querySelectorAll('.sort-arrow').forEach(function (arrow) { arrow.textContent = ''; });
                heading.querySelector('.sort-arrow').textContent = sortAscending ? '▲' : '▼';
            });
        });
    }
    function sortBackups() {
        if (!table) return;
        var column = sortColumn;
        var rows = Array.prototype.slice.call(table.tBodies[0].querySelectorAll('tr[data-sort-name]'));
                rows.sort(function (a, b) {
                    var av = column === 2 ? a.cells[2].textContent.trim() : a.getAttribute('data-sort-name');
                    var bv = column === 2 ? b.cells[2].textContent.trim() : b.getAttribute('data-sort-name');
                    var cmp = av.localeCompare(bv);
                    if (cmp === 0) cmp = a.getAttribute('data-sort-name').localeCompare(b.getAttribute('data-sort-name'));
                    return sortAscending ? cmp : -cmp;
                });
                rows.forEach(function (row) { table.tBodies[0].appendChild(row); });
    }

    var operationBusy = <?=json_encode($busy || $running)?>;
    var previousJob = <?=json_encode($job, JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT | JSON_INVALID_UTF8_SUBSTITUTE)?>;
    function bindDeleteCheck(deleteForm) {
        var check = deleteForm.querySelector('input[name=confirm_delete]');
        var del = deleteForm.querySelector('button');
        check.addEventListener('change', function () { del.disabled = !check.checked || operationBusy; });
    }
    document.querySelectorAll('form.delete-form').forEach(bindDeleteCheck);
    if (!<?=json_encode($selected !== '')?>) return;
    document.querySelectorAll('form.delete-form').forEach(function (deleteForm) {
        deleteForm.querySelector('input[name=confirm_delete]').checked = false;
        deleteForm.querySelector('button').disabled = true;
    });
    var statusUrl = '?disk=' + encodeURIComponent(<?=json_encode($selected)?>) + '&action=backup-status';
    function showRunning(running, snapshot, statuses) {
        document.querySelectorAll('.backup-status').forEach(function (cell) {
            var name = cell.getAttribute('data-snapshot');
            if (!statuses || !Object.prototype.hasOwnProperty.call(statuses, name)) return;
            var status = statuses[name];
            cell.textContent = '';
            if (status.indexOf('Error') === 0) {
                var link = document.createElement('a');
                link.href = '?disk=' + encodeURIComponent(<?=json_encode($selected)?>) + '&action=view-log&snapshot=' + encodeURIComponent(name);
                link.textContent = status;
                cell.appendChild(link);
            } else {
                cell.textContent = status;
            }
        });
        if (button) button.disabled = running || operationBusy;
        document.querySelectorAll('form.delete-form').forEach(function (deleteForm) {
            deleteForm.querySelector('button').disabled = running || operationBusy || !deleteForm.querySelector('input[name=confirm_delete]').checked;
        });
        if (stopForm) stopForm.hidden = !running;
        if (stopButton) stopButton.disabled = !running || stopRequested;
        if (button) {
            button.classList.toggle('is-running', running);
            if (running) button.setAttribute('aria-busy', 'true');
            else button.removeAttribute('aria-busy');
            label.textContent = running ? 'Backup running…' : 'Start backup';
        }
    }
    var pruneAllowed = <?=json_encode((bool) $pruneCandidates)?>;
    function updateJob(job, rsyncRunning) {
        var active = job && (job.status === 'queued' || job.status === 'running');
        operationBusy = !!active || rsyncRunning;
        var op = active ? job.operation : '';
        var status = document.getElementById('job-status');
        var backupLabel = active && job.phase === 'pruning' ? 'Automatically pruning...' : active && job.finalising ? 'Finalising backup...' : active && job.status === 'queued' ? 'Starting backup...' : 'Backup running…';
        status.textContent = active ? ({backup:backupLabel,prune:'Pruning...',delete:'Deleting...'})[op] : '';
        var diskSelect = document.querySelector('select[name=disk]');
        if (diskSelect) diskSelect.disabled = operationBusy;
        document.querySelectorAll('[data-job-control]').forEach(function (control) {
            control.disabled = operationBusy || control.getAttribute('data-unavailable') === 'yes';
        });
        if (button) button.disabled = operationBusy;
        if (!rsyncRunning && op !== 'backup') stopRequested = false;
        if (stopForm) stopForm.hidden = !(rsyncRunning || op === 'backup') || !!(job && job.finalising);
        if (stopButton) {
            stopButton.disabled = !(rsyncRunning || op === 'backup') || !!(job && job.finalising) || stopRequested;
            stopButton.classList.toggle('is-running', stopRequested);
            document.getElementById('stop-button-label').textContent = stopRequested ? 'Stopping...' : 'Stop backup';
            if (stopRequested) stopButton.setAttribute('aria-busy', 'true');
            else stopButton.removeAttribute('aria-busy');
        }
        if (button && op === 'backup') {
            button.classList.add('is-running');
            button.setAttribute('aria-busy', 'true');
            document.getElementById('backup-button-label').textContent = backupLabel;
        }
        if (pruneButton) {
            pruneButton.disabled = operationBusy || !pruneAllowed;
            pruneButton.classList.toggle('is-running', op === 'prune');
            document.getElementById('prune-now-label').textContent = op === 'prune' ? 'Pruning...' : 'Prune now';
        }
        document.querySelectorAll('form.delete-form').forEach(function (f) {
            var del = f.querySelector('button');
            var deleting = op === 'delete' && f.getAttribute('data-snapshot') === job.snapshot;
            del.querySelector('.delete-label').textContent = deleting ? 'Deleting...' : 'Delete';
            del.classList.toggle('is-running', deleting);
            if (deleting) del.setAttribute('aria-busy', 'true');
            else del.removeAttribute('aria-busy');
            del.disabled = operationBusy || !f.querySelector('input[name=confirm_delete]').checked;
        });
        if (previousJob && (previousJob.status === 'queued' || previousJob.status === 'running') && job && !active) {
            var tab = document.querySelector('.tab.active');
            window.location.replace('?disk=' + encodeURIComponent(<?=json_encode($selected)?>) + '&tab=' + encodeURIComponent(tab ? tab.id.slice(4) : 'backups'));
        }
        previousJob = job;
    }
    updateJob(previousJob, <?=json_encode($running)?>);
    function refreshBackups(rows) {
        if (!table || !rows) return;
        var body = table.tBodies[0];
        var existing = Object.create(null);
        body.querySelectorAll('tr[data-sort-name]').forEach(function (row) {
            existing[row.getAttribute('data-sort-name')] = row;
        });
        Object.keys(existing).forEach(function (name) {
            if (!Object.prototype.hasOwnProperty.call(rows, name)) existing[name].remove();
        });
        Object.keys(rows).forEach(function (name) {
            var temporary = document.createElement('tbody');
            temporary.innerHTML = rows[name];
            var fresh = temporary.firstElementChild;
            if (existing[name]) {
                existing[name].cells[2].innerHTML = fresh.cells[2].innerHTML;
                existing[name].cells[4].innerHTML = fresh.cells[4].innerHTML;
            } else {
                body.appendChild(fresh);
                var deleteForm = fresh.querySelector('form.delete-form');
                bindDeleteCheck(deleteForm);
                bindDeleteSubmit(deleteForm);
            }
        });
        var count = Object.keys(rows).length;
        var empty = body.querySelector('tr:not([data-sort-name])');
        if (count && empty) empty.remove();
        if (!count && !empty) body.innerHTML = '<tr><td colspan="5" class="muted">No backups found on this disk.</td></tr>';
        document.getElementById('backups-count').textContent = 'Available backups (' + count + ')';
        sortBackups();
    }
    var polling = false;
    function poll() {
        if (polling) return;
        polling = true;
        fetch(statusUrl, {credentials: 'same-origin', cache: 'no-store'})
            .then(function (response) { return response.ok ? response.json() : null; })
            .then(function (data) {
                if (!data || data.uuid !== <?=json_encode($uuid)?>) return;
                refreshBackups(data.rows);
                pruneAllowed = data.pruneAllowed;
                if (typeof data.running === 'boolean') showRunning(data.running || !!(data.job && (data.job.status === 'queued' || data.job.status === 'running') && data.job.operation === 'backup'), data.snapshot, data.statuses);
                updateJob(data.job, data.running);
                var free = document.getElementById('disk-free');
                if (free && data.free) free.textContent = data.free;
            })
            .catch(function () {})
            .then(function () { polling = false; });
    }
    if (form) form.addEventListener('submit', function (event) { if (operationBusy) { event.preventDefault(); return; } showRunning(true, null, null); });
    if (stopForm) stopForm.addEventListener('submit', function (event) {
        if (stopRequested || stopButton.disabled) { event.preventDefault(); return; }
        if (!window.confirm('Stop the running backup? The incomplete snapshot will be retained.')) {
            event.preventDefault();
        } else {
            stopRequested = true;
            stopButton.disabled = true;
            stopButton.classList.add('is-running');
            stopButton.setAttribute('aria-busy', 'true');
            document.getElementById('stop-button-label').textContent = 'Stopping...';
        }
    });
    function bindDeleteSubmit(deleteForm) {
        deleteForm.addEventListener('submit', function (event) {
            if (operationBusy) { event.preventDefault(); return; }
            var name = deleteForm.getAttribute('data-snapshot');
            if (!window.confirm('Permanently delete backup ' + name + '? This cannot be undone.')) {
                event.preventDefault();
                return;
            }
            operationBusy = true;
            var del = deleteForm.querySelector('button');
            del.disabled = true;
            del.classList.add('is-running');
            del.setAttribute('aria-busy', 'true');
            del.querySelector('.delete-label').textContent = 'Deleting...';
        });
    }
    document.querySelectorAll('form.delete-form').forEach(bindDeleteSubmit);
    // Check live rsync processes, including after reload or navigation.
    poll();
    window.setInterval(poll, 3000);
    window.addEventListener('pageshow', poll);
}());
</script></body></html>
