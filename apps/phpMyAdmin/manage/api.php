<?php
// phpMyAdmin management actions (JSON), for NAS admins only - see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('phpMyAdmin');

// manage/ lives inside the app's install directory (symlinks are resolved in __DIR__)
$app_path           = dirname(__DIR__);
$apps_path          = dirname($app_path);
$password_file      = $apps_path.'/_phpMyAdmin/admin_password';
// Its HTTPS address's own password (the Nginx app asks for it first, unless AUTH=0), and its settings
$site_password_file = $apps_path.'/_phpMyAdmin/site_password';
$settings_file      = $apps_path.'/_phpMyAdmin/settings';
$site_ctl           = $app_path.'/pma_site.sh';

/**
 * Where the Nginx app serves phpMyAdmin: its site (its nginx.json's - offered as phpmyadmin, but it can be renamed).
 *
 * @param string $apps_path Nas_Prog
 *
 * @return array{ state: 'ok'|'no_nginx'|'no_domain'|'off', url: string } Its state and its address ('' unless 'ok')
 */
function pma_site(string $apps_path): array
{
    $sites = $apps_path.'/nginx/lib/sites.php';

    if (!is_file($sites) || !is_dir($apps_path.'/_nginx')) {
        return [
            'state' => 'no_nginx',
            'url'   => '',
        ];
    }

    require_once $sites;

    $settings = sites_load($apps_path.'/_nginx');

    if ($settings['domain'] === '') {
        return [
            'state' => 'no_domain',
            'url'   => '',
        ];
    }

    foreach ($settings['apps'] as $app) {
        if ($app['enabled'] && $app['path'] === '/phpMyAdmin/' && rtrim($app['target'], '/') === 'http://127.0.0.1:80') {
            return [
                'state' => 'ok',
                'url'   => 'https://'.sites_host($settings, $app).'/phpMyAdmin/',
            ];
        }
    }

    return [
        'state' => 'off',
        'url'   => '',
    ];
}

/**
 * Runs SQL as MariaDB's root user, which only accepts local connections without a password. The SQL goes in on its
 * standard input.
 *
 * @param string $sql The SQL
 *
 * @return array{ 0: int, 1: string } [exit code, output]
 */
function pma_sql(string $sql): array
{
    return manage_run([pma_client(), '--user=root', '--password=', '--batch', '--skip-column-names'], [], $sql);
}

/**
 * The client that matches the MariaDB server running: the MariaDB app's when its server runs (WD's 10.5 client warns
 * about the 11.x server's renamed character sets on every connection), otherwise WD's.
 *
 * @return string The client, by path or name
 */
function pma_client(): string
{
    // /usr/libexec/mariadbd leads (through /usr/local/mysql) into the MariaDB app when its server runs
    $mariadb_app = dirname(__DIR__, 2).'/mariadb/';
    $client      = '/usr/local/mysql/bin/mariadb';

    return strpos((string)realpath('/usr/libexec/mariadbd'), $mariadb_app) === 0 && is_file($client) ? $client : 'mysql';
}

/**
 * A string as an SQL literal for MariaDB: quoted, with its backslashes and quotes escaped (passwords may have any visible
 * characters).
 *
 * @param string $text The string
 *
 * @return string The literal
 */
function pma_quote(string $text): string
{
    return "'".str_replace(['\\', "'"], ['\\\\', "\\'"], $text)."'";
}

$action = $_GET['action'] ?? 'status';

if ($action === 'status') {
    list($code, $output) = pma_sql("SELECT VERSION(), @@bind_address, @@port, (SELECT COUNT(*) FROM mysql.user WHERE User = 'admin' AND Host = 'localhost');\n");

    // (its answer is the first line: a client's warnings follow it)
    $fields = $code === 0 ? explode("\t", explode("\n", $output)[0]) : [];
    $rc     = (string)@file_get_contents($app_path.'/apkg.rc');

    manage_json([
        'running'            => count($fields) === 4,
        'mariadb_version'    => $fields[0] ?? '',
        'bind'               => $fields[1] ?? '',
        'port'               => isset($fields[2]) ? (int)$fields[2] : 0,
        'admin_exists'       => isset($fields[3]) && $fields[3] === '1',
        'phpmyadmin_version' => preg_match('/^Version:[ \t]*(\S+)/m', $rc, $m) ? $m[1] : '',
        'site'               => pma_site($apps_path),
        'auth'               => !preg_match('/^AUTH=0$/m', (string)@file_get_contents($settings_file)),
    ]);
}

manage_require_action('phpMyAdmin');

if ($action === 'password') {
    manage_json(['password' => trim((string)@file_get_contents($password_file))]);
}

if ($action === 'set_password') {
    // A new password: the one given (any visible characters - quoted for the SQL), or a random one
    $new = manage_new_password(isset($_POST['password']) ? (string)$_POST['password'] : '');

    // Change it in MariaDB first, then save it (reinstalling the app recreates the account with the saved password)
    list($code, $output) = pma_sql("ALTER USER 'admin'@'localhost' IDENTIFIED BY ".pma_quote($new).";\n");

    if ($code !== 0) {
        manage_fail(500, $output !== '' ? 'MariaDB refused the new password: '.$output : 'MariaDB could not be reached - is it running?');
    }

    if (!manage_write_file($password_file, $new)) {
        manage_fail(500, 'The password was changed in MariaDB, but could not be saved to: '.$password_file);
    }

    manage_json(['password' => $new]);
}

if ($action === 'site_password') {
    manage_json(['password' => trim((string)@file_get_contents($site_password_file))]);
}

if ($action === 'set_site_password') {
    // A new password for its HTTPS address: the one given (any visible characters), or a random one. Nginx reads
    // the new htpasswd file on the next request
    $new = manage_new_password(isset($_POST['password']) ? (string)$_POST['password'] : '');

    list($code, $output) = manage_run(['/bin/sh', $site_ctl, 'set-password'], [], $new."\n");

    if ($code !== 0) {
        manage_fail(500, 'The password could not be saved: '.$output);
    }

    manage_json(['password' => $new]);
}

if ($action === 'auth') {
    $auth = !empty($_POST['auth']);

    if (!manage_write_file($settings_file, 'AUTH='.($auth ? 1 : 0)."\n")) {
        manage_fail(500, 'The setting could not be saved');
    }

    // Its site in the Nginx app follows (its nginx.json rewritten)
    manage_run(['/bin/sh', $site_ctl, 'nginx']);
    manage_json();
}

manage_fail(400, 'Unknown action');
