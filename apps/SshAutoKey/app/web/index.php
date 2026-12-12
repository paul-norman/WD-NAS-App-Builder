<?php
declare(strict_types=1);
require_once dirname(realpath(__FILE__), 2) . '/lib/auth.php';
require_once dirname(realpath(__FILE__), 2) . '/lib/upload.php';
sak_auth_gate();
header('Cache-Control: no-store');
$dir = sak_data_dir();
$archive = $dir . '/ssh-keys.tar.gz';
$message = '';
function h(string $value): string {
    return htmlspecialchars($value, ENT_QUOTES, 'UTF-8');
}
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    try {
        if (!hash_equals($_SESSION['sak_csrf'], (string)($_POST['csrf'] ?? ''))) {
            throw new RuntimeException('Invalid request token');
        }
        switch ($_POST['action'] ?? '') {
            case 'upload':
                storeSshUpload($_FILES['archive'] ?? [], $dir, ($_POST['overwrite'] ?? '') === '1');
                $message = 'Archive saved successfully.';
                break;
            case 'restore':
                if (!is_file($archive)) throw new RuntimeException('No archive configured');
                $script = dirname(realpath(__FILE__), 2) . '/restore_cli.php';
                exec('php ' . escapeshellarg($script) . ' manual 2>&1', $output, $code);
                $message = $code === 0 ? 'Restoration finished. See status below.' : 'Restoration failed or another operation is running.';
                break;
            case 'delete':
                if (($_POST['confirm_delete'] ?? '') !== '1') throw new RuntimeException('Deletion confirmation required');
                $lock = fopen($dir . '/restore.lock', 'c');
                if (!$lock) throw new RuntimeException('Cannot open archive lock');
                try {
                    if (!flock($lock, LOCK_EX | LOCK_NB)) throw new RuntimeException('Archive operation in progress');
                    if (is_file($archive) && !unlink($archive)) throw new RuntimeException('Cannot delete archive');
                    $message = 'Stored archive deleted. Existing SSH files are unchanged.';
                } finally {
                    fclose($lock);
                }
                break;
            default:
                throw new RuntimeException('Unknown action');
        }
    } catch (Throwable $e) {
        $message = $e->getMessage();
    }
    $_SESSION['sak_message'] = $message;
    header('Location: ?', true, 303);
    exit;
}
$message = (string)($_SESSION['sak_message'] ?? '');
unset($_SESSION['sak_message']);
clearstatcache();
$exists = is_file($archive);
$status = is_file($dir . '/last-status') ? (string)file_get_contents($dir . '/last-status') : 'No restoration recorded.';
$csrf = h($_SESSION['sak_csrf']);
?>
<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Ssh Auto-Key</title>
<style>
body{font:16px system-ui,sans-serif;max-width:760px;margin:30px auto;padding:0 20px;color:#222;background:#fff}
header h1{display:flex;align-items:center;gap:12px}header h1 img{width:48px;height:48px}header{display:flex;align-items:center;justify-content:space-between}.header-actions{display:flex;align-items:center;gap:8px;flex-wrap:wrap}header{flex-wrap:wrap}section{border:1px solid #ddd;border-radius:6px;padding:18px;margin:18px 0}button,input{font:inherit}button{padding:8px 14px;cursor:pointer}button:disabled{cursor:default}form{margin:10px 0}small{color:#555}.actions{display:flex;gap:12px;flex-wrap:wrap}pre{white-space:pre-wrap;overflow-wrap:anywhere}
</style></head>
<body>
<header><h1><img src="logo.svg" alt="">Ssh Auto-Key</h1><div class="header-actions"><form method="get"><input type="hidden" name="view" value="password"><button>Change Password</button></form><form method="post"><input type="hidden" name="sak_auth_action" value="logout"><input type="hidden" name="sak_auth_csrf" value="<?= $csrf ?>"><button>Sign out</button></form></div></header>
<?php if ($message !== ''): ?><p role="status"><?= h($message) ?></p><?php endif; ?>
<section><h2>Stored archive</h2>
<p><?= $exists ? 'ssh-keys.tar.gz (' . (string)filesize($archive) . ' bytes)' : 'No archive configured.' ?></p>
<form method="post" enctype="multipart/form-data" id="upload">
<input type="hidden" name="csrf" value="<?= $csrf ?>">
<input type="hidden" name="action" value="upload">
<input type="hidden" name="overwrite" value="0">
<label>Choose archive <input type="file" name="archive" accept=".tar.gz,.tgz" required></label>
<button>Upload</button>
</form><small>Maximum compressed size: 512 KiB. Maximum decompressed TAR size: 2 MiB.</small>
</section>
<section><h2>Restoration</h2><p>Automatic restoration runs after NAS startup when the application is enabled.</p>
<p>Destination: <code>/home/root/.ssh</code></p>
<h3>Last restoration</h3><pre><?= h($status) ?></pre>
<div class="actions">
<form method="post"><input type="hidden" name="csrf" value="<?= $csrf ?>"><input type="hidden" name="action" value="restore"><button <?= $exists ? '' : 'disabled' ?>>Restore now</button></form>
<form method="post" id="delete"><input type="hidden" name="csrf" value="<?= $csrf ?>"><input type="hidden" name="action" value="delete"><input type="hidden" name="confirm_delete" value="0"><button <?= $exists ? '' : 'disabled' ?>>Delete archive</button></form>
</div></section>
<footer><small>Ssh Auto-Key v1.1.0</small></footer>
<script>
document.getElementById('upload').addEventListener('submit', function(e) {
    this.elements.overwrite.value = '0';
    if (<?= $exists ? 'true' : 'false' ?>) {
        if (!confirm('An SSH key archive already exists. Do you want to replace it?')) { e.preventDefault(); return; }
        this.elements.overwrite.value = '1';
    }
});
document.getElementById('delete').addEventListener('submit', function(e) {
    if (!confirm('Delete the stored SSH archive? Existing SSH files will not be deleted.')) { e.preventDefault(); return; }
    this.elements.confirm_delete.value = '1';
});
</script></body></html>
