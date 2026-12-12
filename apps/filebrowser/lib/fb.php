<?php
require_once dirname(__DIR__).'/manage/manage_helpers.php';

// FileBrowser Quantum's settings (settings.json: where it listens, and the folders it offers) and the configuration
// written from them for FileBrowser (config/config.yaml - as JSON, which YAML reads too, so nothing needs escaping by
// hand). Used by the management page, and from the command line through the NAS's PHP CLI (WD's PHP 7.4, or the PHP
// app's 8.5), so it must work on both:
//     php fb.php default <data path> - writes the default settings, if there are none (the Public share, if any)
//     php fb.php config <data path>  - writes config/config.yaml from the settings
const FB_PORT   = 8110;
const FB_TARGET = 'http://127.0.0.1:8110';

/**
 * The settings, as saved (or the defaults for what's missing).
 *
 * @param string $data_path Nas_Prog/_filebrowser
 *
 * @return array{ listen: 'all'|'local', folders: list<array{ name: string, path: string }> }|null The settings (null if
 *         they can't be read)
 */
function fb_settings(string $data_path): ?array
{
    $settings = json_decode((string)@file_get_contents($data_path.'/settings.json'), true);

    if (!is_array($settings) || !isset($settings['folders']) || !is_array($settings['folders'])) {
        return null;
    }

    return [
        'listen'  => isset($settings['listen']) && $settings['listen'] === 'all' ? 'all' : 'local',
        'folders' => array_values($settings['folders']),
    ];
}

/**
 * Saves the settings (only root can read them).
 *
 * @param string                                                                      $data_path Nas_Prog/_filebrowser
 * @param array{ listen: string, folders: list<array{ name: string, path: string }> } $settings  The settings
 *
 * @return bool Whether they were saved
 */
function fb_save_settings(string $data_path, array $settings): bool
{
    $file = $data_path.'/settings.json';

    if (!manage_write_file($file, json_encode($settings, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE)."\n")) {
        return false;
    }

    @chmod($file, 0600);

    return true;
}

/**
 * Checks a folder's name: what FileBrowser shows (and puts in its addresses).
 *
 * @param mixed $name The name
 *
 * @return string '' or the error
 */
function fb_check_name($name): string
{
    if (!is_string($name) || !preg_match('/^[\p{L}\p{N}][\p{L}\p{N} ._-]{0,39}$/u', $name)) {
        return 'Folder names are up to 40 letters, digits, spaces, dots, dashes and underscores (starting with a letter or digit)';
    }

    return '';
}

/**
 * Checks a folder that may be offered: on the NAS's volumes (or a USB drive) - really, symbolic links followed - but
 * not the apps' folder (Nas_Prog: apps' data, passwords included) or the volumes' system folders.
 *
 * @param mixed $path The folder
 *
 * @return string '' or the error
 */
function fb_check_path($path): string
{
    $where = 'The folder must be on the NAS\'s volumes, e.g. /mnt/HD/HD_a2/Public';

    if (!is_string($path) || !preg_match('#^/mnt/(HD/HD_[a-z][0-9]+|USB/[^/]+)(/[^\x00-\x1f]*)?$#', $path)
        || preg_match('#/\.\.?(/|$)#', $path)) {
        return $where;
    }

    if (!is_dir($path)) {
        return 'No such folder: '.$path;
    }

    // Where it really is, symbolic links followed
    $real = realpath($path);

    if ($real === false || !preg_match('#^/mnt/(HD/HD_[a-z][0-9]+|USB/[^/]+)(/|$)#', $real)) {
        return $where;
    }

    if (preg_match('#^/mnt/HD/HD_[a-z][0-9]+/(Nas_Prog|lost\+found|otaclient|restsdk-data|restsdk-info|\.[^/]*)(/|$)#', $real)) {
        return 'That folder holds the NAS\'s or its apps\' own files, so it can\'t be offered';
    }

    return '';
}

/**
 * Writes the default settings, unless there are some: only through the Nginx app when it's installed, and the first
 * volume's Public share, if there's one.
 *
 * @param string $data_path Nas_Prog/_filebrowser
 *
 * @return bool Whether there are settings now
 */
function fb_default_settings(string $data_path): bool
{
    if (fb_settings($data_path) !== null) {
        return true;
    }

    $volume  = dirname(dirname($data_path));
    $public  = $volume.'/Public';
    $folders = is_dir($public) ? [['name' => 'Public', 'path' => $public]] : [];

    return fb_save_settings($data_path, [
        'listen'  => is_dir(dirname($data_path).'/nginx') ? 'local' : 'all',
        'folders' => $folders,
    ]);
}

/**
 * FileBrowser's configuration, from the settings: its database and caches in the app's data folder, the folders as its
 * sources, password logins (no sign-ups), the Nginx app trusted for the visitors' addresses, and the Nginx app's
 * address for its share links.
 *
 * @param string                                                                      $data_path Nas_Prog/_filebrowser
 * @param array{ listen: string, folders: list<array{ name: string, path: string }> } $settings  The settings
 *
 * @return array<string, mixed> The configuration
 */
function fb_config(string $data_path, array $settings): array
{
    $data    = $data_path.'/data';
    $sources = [];

    foreach ($settings['folders'] as $folder) {
        $sources[] = ['path' => $folder['path'], 'name' => $folder['name']];
    }

    // Without a folder, an empty one: FileBrowser needs at least one
    if (!$sources) {
        $sources[] = ['path' => $data.'/empty', 'name' => 'Empty'];
    }

    $http = [
        'port'              => FB_PORT,
        'listen'            => $settings['listen'] === 'all' ? '0.0.0.0' : '127.0.0.1',
        'trustProxyHeaders' => true,
        'trustedProxies'    => ['127.0.0.1'],
    ];
    $site = manage_nginx_site(dirname($data_path), FB_TARGET);

    if ($site['url'] !== '') {
        $http['externalUrl'] = rtrim($site['url'], '/');
    }

    return [
        'server' => [
            'disableUpdateCheck' => true,
            'cacheDir'           => $data.'/cache',
            'cacheDirCleanup'    => true,
            'cacheDirMaxSizeMB'  => 2048,
            'database'           => ['path' => $data.'/filebrowser.sqlite'],
            'filesystem'         => ['createFilePermission' => '664', 'createDirectoryPermission' => '775'],
            'logging'            => [['levels' => 'info|warning|error', 'apiLevels' => 'warning|error', 'noColors' => true]],
            'sources'            => $sources,
        ],
        'auth' => [
            'methods' => [
                'password' => ['enabled' => true, 'minLength' => 12, 'signup' => false],
            ],
        ],
        'userDefaults' => [
            'account' => ['disableUpdateNotifications' => true],
        ],
        'http' => $http,
    ];
}

/**
 * Writes FileBrowser's configuration from the settings (readable by its user, not changed by it).
 *
 * @param string $data_path Nas_Prog/_filebrowser
 *
 * @return string '' or the error
 */
function fb_write_config(string $data_path): string
{
    $settings = fb_settings($data_path);

    if ($settings === null) {
        return 'The settings could not be read: '.$data_path.'/settings.json';
    }

    $file = $data_path.'/config/config.yaml';
    $json = json_encode(fb_config($data_path, $settings), JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE);

    if (!manage_write_file($file, $json."\n")) {
        return 'Its configuration could not be written: '.$file;
    }

    @chmod($file, 0644);

    return '';
}

if (PHP_SAPI === 'cli' && isset($argv[0]) && realpath($argv[0]) === __FILE__) {
    if (!isset($argv[1], $argv[2]) || !in_array($argv[1], ['default', 'config'], true) || !is_dir($argv[2])) {
        fwrite(STDERR, "Usage: php fb.php default|config <data path>\n");

        exit(2);
    }

    if ($argv[1] === 'default') {
        exit(fb_default_settings($argv[2]) ? 0 : 1);
    }

    $error = fb_write_config($argv[2]);

    if ($error !== '') {
        fwrite(STDERR, $error."\n");

        exit(1);
    }
}
