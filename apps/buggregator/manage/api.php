<?php
// Buggregator's management actions (JSON), for NAS admins only - see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('buggregator');

// manage/ lives inside the app's install directory (symlinks are resolved in __DIR__)
$app_path      = dirname(__DIR__);
$apps_path     = dirname($app_path);
$data_path     = $apps_path.'/_buggregator';
$settings_file = $data_path.'/settings';
$ctl           = $app_path.'/buggregator_ctl.sh';

require $app_path.'/lib/buggregator.php';

$action = isset($_GET['action']) ? $_GET['action'] : 'status';

if ($action === 'status') {
    $settings = buggregator_settings($settings_file);
    $running  = manage_pid_running('/var/run/buggregator.pid');

    list($code, $body) = $running ? manage_http_get(BUGGREGATOR_INNER.'/api/version') : [0, ''];

    $version = json_decode($body, true);
    $log     = @file($data_path.'/buggregator.log', FILE_IGNORE_NEW_LINES) ?: [];

    manage_json([
        'running'        => $running,
        'answering'      => $code === 200 && isset($version['version']),
        'version'        => isset($version['version']) ? ltrim((string)$version['version'], 'v') : '',
        'site'           => manage_nginx_site($apps_path, BUGGREGATOR_TARGET),
        'listen'         => $settings['LISTEN'] === 'local' ? 'local' : 'all',
        'keep_days'      => (int)$settings['KEEP_DAYS'],
        'max_mb'         => (int)$settings['MAX_MB'],
        'local_requests' => $settings['LOCAL_REQUESTS'] === '1',
        'log'            => array_slice($log, -30),
    ]);
}

// Everything else changes something (or shows a password): a POST with the page's CSRF token
manage_require_action('buggregator');

if ($action === 'password') {
    manage_json(['password' => trim((string)@file_get_contents($data_path.'/password'))]);
}

if ($action === 'set_password') {
    // The password typed (any visible characters), or a generated one
    $password = manage_new_password(isset($_POST['password']) ? (string)$_POST['password'] : '');

    list($code, $output) = manage_run(['/bin/sh', $ctl, 'set-password'], [], $password."\n");

    if ($code !== 0) {
        manage_fail(500, 'The password could not be set: '.$output);
    }

    manage_json(['password' => $password]);
}

if ($action === 'settings') {
    $listen    = isset($_POST['listen']) && $_POST['listen'] === 'local' ? 'local' : 'all';
    $keep_days = isset($_POST['keep_days']) ? (string)$_POST['keep_days'] : '';
    $max_mb    = isset($_POST['max_mb']) ? (string)$_POST['max_mb'] : '';
    $requests  = empty($_POST['local_requests']) ? 0 : 1;

    if (!preg_match('/^\d{1,4}$/D', $keep_days)) {
        manage_fail(400, 'Keep events for 0 to 9999 days (0: until there\'s no room)');
    }

    if (!preg_match('/^\d{2,6}$/D', $max_mb) || (int)$max_mb < 50) {
        manage_fail(400, 'Its data can use 50 to 999999 MB');
    }

    $lines = ['LISTEN='.$listen, 'KEEP_DAYS='.(int)$keep_days, 'MAX_MB='.(int)$max_mb, 'LOCAL_REQUESTS='.$requests];

    if (!manage_write_file($settings_file, implode("\n", $lines)."\n")) {
        manage_fail(500, 'The settings could not be saved');
    }
}

if ($action === 'settings' || $action === 'restart') {
    list($code, $output) = manage_run(['/bin/sh', $ctl, 'restart']);

    if ($code !== 0) {
        manage_fail(500, 'Buggregator could not be started: '.$output);
    }

    manage_json();
}

if ($action === 'test_sms') {
    // As a program would send it, through Twilio's API
    $message = http_build_query([
        'From' => '+15550001111',
        'To'   => '+15550002222',
        'Body' => 'A test from the NAS. Your code is '.random_int(100000, 999999),
    ]);

    list($code) = manage_http_request('POST', BUGGREGATOR_TARGET.'/2010-04-01/Accounts/TEST/Messages.json', $message, 5, [], 'application/x-www-form-urlencoded');

    if ($code !== 201) {
        manage_fail(500, 'Buggregator did not take the message'.($code ? ' (HTTP '.$code.')' : ': is it running?'));
    }

    manage_json();
}

manage_fail(400, 'Unknown action');
