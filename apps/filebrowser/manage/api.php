<?php
// FileBrowser Quantum's management actions (JSON), for NAS admins only - see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('filebrowser');

// manage/ lives inside the app's install directory (symlinks are resolved in __DIR__)
$app_path  = dirname(__DIR__);
$apps_path = dirname($app_path);
$data_path = $apps_path.'/_filebrowser';
$ctl       = $app_path.'/fb_ctl.sh';

require $app_path.'/lib/fb.php';

/**
 * Restarts FileBrowser with its control script (stop, then start), failing the request if it doesn't start.
 *
 * @param string $ctl The app's control script
 *
 * @return void
 */
function fb_restart(string $ctl): void
{
    manage_run(['/bin/sh', $ctl, 'stop']);

    list($code, $output) = manage_run(['/bin/sh', $ctl, 'start']);

    if ($code !== 0) {
        manage_fail(500, 'FileBrowser Quantum could not be started: '.$output);
    }
}

/**
 * What FileBrowser's user can do in a folder.
 *
 * @param string $ctl  The app's control script
 * @param string $path The folder
 *
 * @return 'write'|'read'|'none' Its access
 */
function fb_folder_access(string $ctl, string $path): string
{
    list($code) = manage_run(['/bin/sh', $ctl, 'check-folder', $path]);

    return $code === 0 ? 'write' : ($code === 1 ? 'read' : 'none');
}

/**
 * The settings, failing the request if they can't be read.
 *
 * @param string $data_path Nas_Prog/_filebrowser
 *
 * @return array{ listen: 'all'|'local', folders: list<array{ name: string, path: string }> } The settings
 */
function fb_require_settings(string $data_path): array
{
    $settings = fb_settings($data_path);

    if ($settings === null) {
        manage_fail(500, 'FileBrowser Quantum\'s settings could not be read: '.$data_path.'/settings.json');
    }

    return $settings;
}

/**
 * Saves the settings, failing the request if they can't be saved.
 *
 * @param string                                                                      $data_path Nas_Prog/_filebrowser
 * @param array{ listen: string, folders: list<array{ name: string, path: string }> } $settings  The settings
 *
 * @return void
 */
function fb_require_save(string $data_path, array $settings): void
{
    if (!fb_save_settings($data_path, $settings)) {
        manage_fail(500, 'The settings could not be saved');
    }
}

$action = isset($_GET['action']) ? $_GET['action'] : 'status';

if ($action === 'status') {
    $settings = fb_require_settings($data_path);
    $running  = manage_pid_running('/var/run/filebrowser.pid');

    list($code, $health) = $running ? manage_http_get(FB_TARGET.'/health') : [0, ''];

    // Its version: the package's, without its own revision (the program prints it only after a slow start)
    $version = preg_match('/^Version:\s*(\S+)/m', (string)@file_get_contents($app_path.'/apkg.rc'), $m)
        ? preg_replace('/-\d+$/', '', $m[1]) : '';
    $folders = [];

    foreach ($settings['folders'] as $folder) {
        $folders[] = [
            'name' => $folder['name'],
            'path' => $folder['path'],
            'can'  => is_dir($folder['path']) ? fb_folder_access($ctl, $folder['path']) : 'missing',
        ];
    }

    $log = array_values(array_filter(@file($data_path.'/filebrowser.log', FILE_IGNORE_NEW_LINES) ?: [], function (string $line): bool {
        return trim($line) !== '';
    }));

    manage_json([
        'running'   => $running,
        'answering' => $code === 200 && strpos($health, 'ok') !== false,
        'version'   => $version,
        'site'      => manage_nginx_site($apps_path, FB_TARGET),
        'listen'    => $settings['listen'],
        'folders'   => $folders,
        'admin'     => is_file($data_path.'/admin_password'),
        'log'       => array_slice($log, -30),
    ]);
}

// Everything else changes something (or shows a password): a POST with the page's CSRF token
manage_require_action('filebrowser');

if ($action === 'password') {
    $password = trim((string)@file_get_contents($data_path.'/admin_password'));

    if ($password === '') {
        manage_fail(404, 'The admin account isn\'t made yet: FileBrowser Quantum makes it when it first starts');
    }

    manage_json(['password' => $password]);
}

if ($action === 'new_password') {
    // The password typed (any visible characters), or a generated one
    $password = manage_new_password(isset($_POST['password']) ? (string)$_POST['password'] : '');

    list($code, $output) = manage_run(['/bin/sh', $ctl, 'password'], [], $password);

    if ($code !== 0) {
        manage_fail(500, 'The password could not be set: '.$output);
    }

    manage_json(['password' => $password]);
}

if ($action === 'save_folder') {
    $settings = fb_require_settings($data_path);
    $old      = isset($_POST['old_name']) ? (string)$_POST['old_name'] : '';
    $name     = isset($_POST['name']) ? trim((string)$_POST['name']) : '';
    $path     = isset($_POST['path']) ? rtrim(trim((string)$_POST['path']), '/') : '';
    $error    = fb_check_name($name);

    if ($error === '') {
        $error = fb_check_path($path);
    }

    if ($error !== '') {
        manage_fail(400, $error);
    }

    $index = -1;

    foreach ($settings['folders'] as $i => $folder) {
        if ($old !== '' && $folder['name'] === $old) {
            $index = $i;
        } elseif (strtolower($folder['name']) === strtolower($name)) {
            manage_fail(400, 'Another folder is already called '.$folder['name']);
        } elseif ($folder['path'] === $path) {
            manage_fail(400, 'That folder is already offered, as '.$folder['name']);
        }
    }

    if ($old !== '' && $index < 0) {
        manage_fail(404, 'No such folder: '.$old);
    }

    $entry = ['name' => $name, 'path' => $path];

    if ($index >= 0) {
        $settings['folders'][$index] = $entry;
    } else {
        $settings['folders'][] = $entry;
    }

    fb_require_save($data_path, $settings);
    fb_restart($ctl);
    manage_json(['can' => fb_folder_access($ctl, $path)]);
}

if ($action === 'remove_folder') {
    $settings = fb_require_settings($data_path);
    $name     = isset($_POST['name']) ? (string)$_POST['name'] : '';
    $kept     = array_values(array_filter($settings['folders'], function (array $folder) use ($name): bool {
        return $folder['name'] !== $name;
    }));

    if (count($kept) === count($settings['folders'])) {
        manage_fail(404, 'No such folder: '.$name);
    }

    $settings['folders'] = $kept;

    fb_require_save($data_path, $settings);
    fb_restart($ctl);
    manage_json();
}

if ($action === 'settings') {
    $settings           = fb_require_settings($data_path);
    $settings['listen'] = isset($_POST['listen']) && $_POST['listen'] === 'all' ? 'all' : 'local';

    fb_require_save($data_path, $settings);
    fb_restart($ctl);
    manage_json();
}

if ($action === 'restart') {
    fb_restart($ctl);
    manage_json();
}

manage_fail(400, 'Unknown action');
