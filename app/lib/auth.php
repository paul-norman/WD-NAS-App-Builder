<?php
/* SshAutoKey local administrator authentication, PHP 7.4. */
declare(strict_types=1);
function sak_data_dir(): string {
    $path = dirname(__DIR__) . '/../_SshAutoKey';
    $real = realpath($path);
    if ($real === false || is_link($path) || !is_dir($real)) throw new RuntimeException('Private data directory unavailable.');
    return $real;
}
function sak_admin_file(): string { return sak_data_dir() . '/admin.json'; }
function sak_token_file(): string { return sak_data_dir() . '/setup-token'; }
function sak_read_admin(): ?array {
    $path = sak_admin_file();
    if (is_link($path)) throw new RuntimeException('Invalid administrator file.');
    if (!is_file($path)) return null;
    $value = json_decode((string)file_get_contents($path), true);
    if (!is_array($value) || !isset($value['hash']) || !is_string($value['hash'])) throw new RuntimeException('Invalid administrator configuration.');
    return $value;
}
function sak_save_admin(string $password): void {
    $dir = sak_data_dir();
    $tmp = tempnam($dir, '.admin-');
    if ($tmp === false) throw new RuntimeException('Cannot create administrator file.');
    $data = json_encode(['hash'=>password_hash($password, PASSWORD_DEFAULT)]);
    if ($data === false || file_put_contents($tmp, $data, LOCK_EX) === false || !chmod($tmp, 0600) || !rename($tmp, sak_admin_file())) {
        @unlink($tmp); throw new RuntimeException('Cannot save administrator credentials.');
    }
}
function sak_auth_gate(): void {
    // No authentication bypass: CLI invocation is not a web session.
    if (PHP_SAPI === 'cli') throw new RuntimeException('Authentication gate requires a web request.');
    // WD My Cloud OS5 exposes HTTPS on port 8543 without always setting
    // the usual HTTPS CGI variable. Match the working EncDiskManager check.
    $https = isset($_SERVER['HTTPS'])
        && $_SERVER['HTTPS'] !== ''
        && strtolower((string)$_SERVER['HTTPS']) !== 'off';
    if (!$https) {
        $https = isset($_SERVER['SERVER_PORT'])
            && (string)$_SERVER['SERVER_PORT'] === '8543';
    }
    if (!$https) {
        http_response_code(403); exit('SshAutoKey requires HTTPS.');
    }
    ini_set('session.use_strict_mode', '1');
    ini_set('session.cookie_httponly', '1');
    ini_set('session.cookie_secure', '1');
    ini_set('session.cookie_samesite', 'Strict');
    session_name('SshAutoKeySession');
    session_start();
    if (!isset($_SESSION['sak_csrf'])) $_SESSION['sak_csrf'] = bin2hex(random_bytes(24));
    $admin = sak_read_admin();
    $error = '';
    if ($_SERVER['REQUEST_METHOD'] === 'POST' && isset($_POST['sak_auth_action'])) {
        if (!hash_equals($_SESSION['sak_csrf'], (string)($_POST['sak_auth_csrf'] ?? ''))) $error='Invalid request token.';
        elseif ($_POST['sak_auth_action'] === 'logout') {
            $_SESSION = []; session_regenerate_id(true);
            header('Location: ?', true, 303);
            exit;
        } elseif ($_POST['sak_auth_action'] === 'change_password' && $admin !== null && !empty($_SESSION['sak_authenticated'])) {
            $current = (string)($_POST['current_password'] ?? '');
            $password = (string)($_POST['password'] ?? '');
            if (!password_verify($current, $admin['hash'])) $error = 'Current password is incorrect.';
            elseif (strlen($password) < 12) $error = 'New password must contain at least 12 characters.';
            elseif ($password !== (string)($_POST['confirm_password'] ?? '')) $error = 'New passwords do not match.';
            else {
                sak_save_admin($password);
                session_regenerate_id(true);
                $_SESSION['sak_message'] = 'Password changed successfully.';
                header('Location: ?', true, 303);
                exit;
            }
        } elseif ($_POST['sak_auth_action'] === 'setup' && $admin === null) {
            $tokenPath = sak_token_file();
            $token = !is_link($tokenPath) && is_file($tokenPath) ? trim((string)file_get_contents($tokenPath)) : '';
            $password = (string)($_POST['password'] ?? '');
            if ($token !== '' && hash_equals($token, (string)($_POST['setup_token'] ?? '')) && strlen($password) >= 12) {
                sak_save_admin($password); @unlink($tokenPath); $admin = sak_read_admin();
                session_regenerate_id(true); $_SESSION['sak_authenticated']=true;
                // Finish authentication before processing application requests.
                header('Location: ?', true, 303);
                exit;
            } else $error='Invalid setup code or password shorter than 12 characters.';
        } elseif ($_POST['sak_auth_action'] === 'login' && $admin !== null) {
            if (password_verify((string)($_POST['password'] ?? ''), $admin['hash'])) {
                session_regenerate_id(true); $_SESSION['sak_authenticated']=true;
                // Finish authentication before processing application requests.
                header('Location: ?', true, 303);
                exit;
            } else $error='Invalid password.';
        }
    }
    if ($admin !== null && !empty($_SESSION['sak_authenticated'])) {
        if (($_GET['view'] ?? '') !== 'password' && ($_POST['sak_auth_action'] ?? '') !== 'change_password') return;
        header('Cache-Control: no-store');
        $csrf = htmlspecialchars($_SESSION['sak_csrf'], ENT_QUOTES, 'UTF-8');
        echo '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Ssh Auto-Key - Change Password</title><style>body{font:16px system-ui;max-width:420px;margin:8vh auto;padding:20px}h1{display:flex;align-items:center;gap:12px}h1 img{width:48px;height:48px}input,button{display:block;margin:12px 0;padding:10px;width:100%;box-sizing:border-box}</style></head><body><h1><img src="logo.svg" alt="">Ssh Auto-Key</h1><h2>Change Password</h2>';
        if ($error !== '') echo '<p role="alert">'.htmlspecialchars($error, ENT_QUOTES, 'UTF-8').'</p>';
        echo '<form method="post" action="?view=password"><input type="hidden" name="sak_auth_action" value="change_password"><input type="hidden" name="sak_auth_csrf" value="'.$csrf.'"><label>Current password<input type="password" name="current_password" autocomplete="current-password" required></label><label>New password<input type="password" name="password" autocomplete="new-password" minlength="12" required></label><label>Confirm new password<input type="password" name="confirm_password" autocomplete="new-password" minlength="12" required></label><button>Change Password</button></form><a href="?">Cancel</a></body></html>';
        exit;
    }
    header('Content-Type: text/html; charset=utf-8');
    $csrf=htmlspecialchars($_SESSION['sak_csrf'], ENT_QUOTES, 'UTF-8');
    $heading=$admin === null ? 'Administrator setup' : 'Administrator login';
    $action=$admin === null ? 'setup' : 'login';
    echo '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Ssh Auto-Key login</title><style>body{font:16px system-ui;max-width:420px;margin:8vh auto;padding:20px}h1{display:flex;align-items:center;gap:12px}h1 img{width:48px;height:48px}input,button{display:block;margin:12px 0;padding:10px;width:100%;box-sizing:border-box}</style></head><body><h1><img src="logo.svg" alt="">Ssh Auto-Key</h1><h2>'.htmlspecialchars($heading,ENT_QUOTES,'UTF-8').'</h2>';
    if ($error !== '') echo '<p role="alert">'.htmlspecialchars($error,ENT_QUOTES,'UTF-8').'</p>';
    echo '<form method="post"><input type="hidden" name="sak_auth_action" value="'.$action.'"><input type="hidden" name="sak_auth_csrf" value="'.$csrf.'">';
    if ($admin === null) echo '<label>One-time setup code<input name="setup_token" autocomplete="off" required></label>';
    echo '<label>Password<input type="password" name="password" autocomplete="'.($admin===null?'new-password':'current-password').'" required></label><button>'.($admin===null?'Create administrator':'Sign in').'</button></form></body></html>';
    exit;
}
