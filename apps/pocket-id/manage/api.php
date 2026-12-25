<?php
// Pocket ID's management actions (JSON), for NAS admins only - see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('pocket-id');

// manage/ lives inside the app's install directory (symlinks are resolved in __DIR__)
$app_path      = dirname(__DIR__);
$apps_path     = dirname($app_path);
$data_path     = $apps_path.'/_pocket-id';
$settings_file = $data_path.'/settings';
$ctl           = $app_path.'/pocketid_ctl.sh';

require $app_path.'/lib/pocketid.php';

/**
 * Runs one of the control script's commands, failing the request if it fails.
 *
 * @param string       $ctl     The app's control script
 * @param list<string> $command The command and its arguments (e.g. restart)
 * @param string       $error   What failed, for the error message
 *
 * @return string What it printed
 */
function pocketid_ctl(string $ctl, array $command, string $error): string
{
    list($code, $output) = manage_run(array_merge(['/bin/sh', $ctl], $command));

    if ($code !== 0) {
        manage_fail(500, $error.($output !== '' ? ': '.$output : ' (see /tmp/debug_apkg)'));
    }

    return $output;
}

/**
 * The address Pocket ID was started with (its passkeys belong to it).
 *
 * @param string $data_path Nas_Prog/_pocket-id
 *
 * @return string The address, without a / at its end ('' if it hasn't had one yet)
 */
function pocketid_running_url(string $data_path): string
{
    $env = (string)@file_get_contents($data_path.'/pocket-id.env');

    return preg_match("/^APP_URL='(https:[^']*)'/m", $env, $m) ? $m[1] : '';
}

$settings   = pocketid_settings($settings_file);
$backup_dir = $settings['BACKUP_DIR'] !== '' ? $settings['BACKUP_DIR'] : $data_path.'/backups';
$site       = manage_nginx_site($apps_path, POCKETID_TARGET);
$site_url   = rtrim($site['url'], '/');
$action     = isset($_GET['action']) ? $_GET['action'] : 'status';

if ($action === 'status') {
    $running = manage_pid_running('/var/run/pocket-id.pid');
    $url     = pocketid_running_url($data_path);

    list($code) = $running ? manage_http_get(POCKETID_TARGET.'/healthz') : [0];

    // Its version: the package's, without its own revision
    $version = preg_match('/^Version:\s*(\S+)/m', (string)@file_get_contents($app_path.'/apkg.rc'), $m)
        ? preg_replace('/-\d+$/', '', $m[1]) : '';
    $backups = [];

    foreach (glob($backup_dir.'/pocket-id-*.zip') ?: [] as $file) {
        $backups[] = [
            'name' => basename($file),
            'size' => filesize($file),
            'time' => filemtime($file),
        ];
    }

    usort($backups, function (array $a, array $b): int {
        return strcmp($b['name'], $a['name']);
    });

    $log = @file($data_path.'/pocket-id.log', FILE_IGNORE_NEW_LINES) ?: [];

    manage_json([
        'running'            => $running,
        'answering'          => $code === 204,
        'version'            => $version,
        'site'               => $site,
        // Its site's address isn't the one it's running with: never had one yet, or it was changed
        'restart_needed'     => $site_url !== '' && $url !== $site_url,
        'old_url'            => $url !== $site_url ? $url : '',
        'has_key'            => is_file($data_path.'/encryption_key'),
        'backup_dir'         => $settings['BACKUP_DIR'],
        'backup_dir_default' => $data_path.'/backups',
        'backup_keep'        => (int)$settings['BACKUP_KEEP'],
        'backups'            => array_slice($backups, 0, 30),
        'log'                => array_slice($log, -30),
    ]);
}

// Everything else changes something (or shows a secret): a POST with the page's CSRF token
manage_require_action('pocket-id');

if ($action === 'key') {
    $key = trim((string)@file_get_contents($data_path.'/encryption_key'));

    if ($key === '') {
        manage_fail(404, 'There is no encryption key yet: it\'s made when Pocket ID is first set up');
    }

    manage_json(['key' => $key]);
}

if ($action === 'link') {
    $user = isset($_POST['user']) ? trim((string)$_POST['user']) : '';

    if (!preg_match('/^[^\x00-\x1f\x7f]{1,254}$/u', $user)) {
        manage_fail(400, 'Whose link? Give their user name or email address in Pocket ID');
    }

    if ($site_url === '') {
        manage_fail(400, 'Pocket ID has no address yet: passkeys need its HTTPS site in the Nginx app');
    }

    // The link has the address Pocket ID runs with: its site's now
    if (pocketid_running_url($data_path) !== $site_url) {
        pocketid_ctl($ctl, ['restart'], 'Pocket ID could not be started');
    }

    manage_json(['link' => pocketid_ctl($ctl, ['link', $user], 'No link could be made')]);
}

if ($action === 'backup_settings') {
    $folder = isset($_POST['dir']) ? rtrim(trim((string)$_POST['dir']), '/') : '';
    $keep   = isset($_POST['keep']) ? (int)$_POST['keep'] : 0;
    $error  = $keep < 1 || $keep > 365 ? 'Keep between 1 and 365 backups' : pocketid_check_backup_folder($folder);

    if ($error !== '') {
        manage_fail(400, $error);
    }

    if (!manage_write_file($settings_file, "BACKUP_DIR={$folder}\nBACKUP_KEEP={$keep}\n")) {
        manage_fail(500, 'The settings could not be saved');
    }

    manage_json();
}

if ($action === 'backup_now') {
    pocketid_ctl($ctl, ['backup'], 'The backup failed');
    manage_json();
}

if ($action === 'restart') {
    pocketid_ctl($ctl, ['restart'], 'Pocket ID could not be started');
    manage_json();
}

manage_fail(400, 'Unknown action');
