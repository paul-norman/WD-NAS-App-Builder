<?php
// μTube's management actions (JSON), for NAS admins only - see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('utube');

// manage/ lives inside the app's install directory (symlinks are resolved in __DIR__)
$app_path      = dirname(__DIR__);
$apps_path     = dirname($app_path);
$data_path     = $apps_path.'/_utube';
$settings_file = $data_path.'/settings';
$stealth_env   = $apps_path.'/_stealth-browser/.env';
$ctl           = $app_path.'/utube_ctl.sh';
// Its address on the NAS itself (also in its nginx.json, for the Nginx app)
$target        = 'http://127.0.0.1:8105';

/**
 * Reads the app's settings (KEY=value lines, also read by its control script).
 *
 * @param string $file The settings file
 *
 * @return array<string, string> Each setting's value
 */
function utube_settings(string $file): array
{
    $settings = [];

    foreach (@file($file, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        $parts = explode('=', $line, 2);

        if (count($parts) === 2 && !isset($settings[$parts[0]])) {
            $settings[$parts[0]] = $parts[1];
        }
    }

    return $settings;
}

/**
 * Saves settings, keeping the others.
 *
 * @param string                $file   The settings file (KEY=value lines, also read by the app's control script)
 * @param array<string, string> $values The settings to set (one line each)
 *
 * @return bool Whether they were saved
 */
function utube_save_settings(string $file, array $values): bool
{
    $text = (string)@file_get_contents($file);

    foreach ($values as $key => $value) {
        $text = (string)preg_replace('/^'.preg_quote($key, '/').'=.*\n?/m', '', $text);
        $text = rtrim($text, "\n").($text !== '' ? "\n" : '').$key.'='.$value."\n";
    }

    return manage_write_file($file, $text);
}

/**
 * The Stealth Browser recipe on this NAS: whether it's installed, and whether its API answers (at its port, from its
 * .env).
 *
 * @param string $env The recipe's .env
 *
 * @return array{installed: bool, answering: bool} What was found
 */
function utube_stealth(string $env): array
{
    $text = @file_get_contents($env);

    if ($text === false) {
        return ['installed' => false, 'answering' => false];
    }

    $port = preg_match('/^PORT=["\']?(\d+)/m', $text, $m) ? $m[1] : '3917';

    list($code) = manage_http_get('http://127.0.0.1:'.$port.'/health');

    return ['installed' => true, 'answering' => $code === 200];
}

/**
 * Restarts it with its control script (stop, then start), failing the request if it doesn't start.
 *
 * @param string $ctl The app's control script
 *
 * @return void
 */
function utube_restart(string $ctl): void
{
    manage_run(['/bin/sh', $ctl, 'stop']);

    list($code, $output) = manage_run(['/bin/sh', $ctl, 'start']);

    if ($code !== 0) {
        manage_fail(500, 'μTube could not be started: '.$output);
    }
}

$action = isset($_GET['action']) ? $_GET['action'] : 'status';

if ($action === 'status') {
    $running  = manage_pid_running('/var/run/utube.pid');
    $settings = utube_settings($settings_file);

    list($code, $body) = $running ? manage_http_get($target.'/healthz') : [0, ''];
    $health            = json_decode((string)$body, true);
    list(, $setup)     = $running ? manage_run(['/bin/sh', $ctl, 'setup-code']) : [0, ''];
    $potoken           = isset($settings['POTOKEN']) ? $settings['POTOKEN'] : 'none';

    $log = @file($data_path.'/utube.log', FILE_IGNORE_NEW_LINES) ?: [];

    manage_json([
        'running'      => $running,
        'answering'    => $code === 200,
        'version'      => is_array($health) && isset($health['version']) ? (string)$health['version'] : '',
        'setup_code'   => trim($setup),
        'listen'       => isset($settings['LISTEN']) && $settings['LISTEN'] === 'all' ? 'all' : 'local',
        'source_order' => isset($settings['SOURCE_ORDER']) && $settings['SOURCE_ORDER'] === 'sabr-first'
            ? 'sabr-first' : 'direct-first',
        'potoken'      => in_array($potoken, ['stealth', 'other'], true) ? $potoken : 'none',
        'potoken_url'  => isset($settings['POTOKEN_URL']) ? $settings['POTOKEN_URL'] : '',
        'has_token'    => isset($settings['POTOKEN_TOKEN']) && $settings['POTOKEN_TOKEN'] !== '',
        'stealth'      => utube_stealth($stealth_env),
        'site'         => manage_nginx_site($apps_path, $target),
        'log'          => array_slice($log, -20),
    ]);
}

// Everything else changes something: a POST with the page's CSRF token
manage_require_action('utube');

if ($action === 'listen') {
    $listen = isset($_POST['listen']) && $_POST['listen'] === 'all' ? 'all' : 'local';

    if (!utube_save_settings($settings_file, ['LISTEN' => $listen])) {
        manage_fail(500, 'The setting could not be saved');
    }

    utube_restart($ctl);
    manage_json();
}

if ($action === 'playback') {
    $potoken = isset($_POST['potoken']) ? (string)$_POST['potoken'] : '';
    $order   = isset($_POST['source_order']) && $_POST['source_order'] === 'sabr-first' ? 'sabr-first' : 'direct-first';

    if (!in_array($potoken, ['none', 'stealth', 'other'], true)) {
        manage_fail(400, 'Choose where PO tokens come from');
    }

    $values = ['POTOKEN' => $potoken, 'SOURCE_ORDER' => $order];

    if ($potoken === 'stealth' && !is_file($stealth_env)) {
        manage_fail(400, 'The Stealth Browser recipe is not installed (install it from the Store first)');
    }

    if ($potoken === 'other') {
        $url   = trim(isset($_POST['url']) ? (string)$_POST['url'] : '');
        $token = isset($_POST['token']) ? (string)$_POST['token'] : '';

        if (!preg_match('#^https?://[^\s/?\#]+(/[^\s?\#]*)?$#', $url)) {
            manage_fail(400, 'The address must start with http:// or https://, e.g. http://192.168.1.20:3917');
        }

        $values['POTOKEN_URL'] = rtrim($url, '/');

        // Empty keeps the token saved before; "clear" (a checkbox) removes it
        if (!empty($_POST['clear_token'])) {
            $values['POTOKEN_TOKEN'] = '';
        } elseif ($token !== '') {
            if (!preg_match('/^[^\x00-\x20\x7f]{1,512}$/', $token)) {
                manage_fail(400, 'The token can\'t contain spaces or control characters');
            }

            $values['POTOKEN_TOKEN'] = $token;
        }
    }

    if (!utube_save_settings($settings_file, $values)) {
        manage_fail(500, 'The settings could not be saved');
    }

    utube_restart($ctl);
    manage_json();
}

if ($action === 'doctor') {
    list(, $output) = manage_run(['/bin/sh', $ctl, 'doctor']);

    manage_json(['report' => trim($output)]);
}

if ($action === 'restart') {
    utube_restart($ctl);
    manage_json();
}

manage_fail(400, 'Unknown action');
