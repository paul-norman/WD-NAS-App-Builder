<?php
require_once dirname(__DIR__).'/manage/manage_helpers.php';

// Pocket ID's address in the Nginx app and its settings. Used by the management page, and by pocketid_ctl.sh through the
// NAS's PHP CLI (WD's PHP 7.4, or the PHP app's 8.5), so it must work on both:
//     php pocketid.php url <apps path> - prints Pocket ID's address (e.g. https://id.nas.example.com), if it has one
const POCKETID_TARGET = 'http://127.0.0.1:1411';

/**
 * The app's settings, with defaults.
 *
 * @param string $file The settings file (KEY=value lines, also read by the app's control script)
 *
 * @return array{ BACKUP_DIR: string, BACKUP_KEEP: string } The settings
 */
function pocketid_settings(string $file): array
{
    $settings = [
        'BACKUP_DIR'  => '',
        'BACKUP_KEEP' => '14',
    ];

    foreach (@file($file, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        if (preg_match('/^([A-Z_]+)=(.*)$/', $line, $m) && isset($settings[$m[1]])) {
            $settings[$m[1]] = $m[2];
        }
    }

    return $settings;
}

/**
 * Checks the folder backups go in.
 *
 * @param string $folder The folder ('' for the app's own)
 *
 * @return string '' or the error
 */
function pocketid_check_backup_folder(string $folder): string
{
    if ($folder === '') {
        return '';
    }

    // On the NAS's volumes or USB drives (no line breaks or quotes, which pocketid_ctl.sh couldn't take), in a folder
    // that exists or can be created in one that does
    if (!preg_match('#^/(mnt/HD|mnt/USB|shares)/[^"\'\\\\\x00-\x1f]+$#', $folder)) {
        return 'Backups go in a folder on the NAS\'s volumes or USB drives, e.g. /mnt/HD/HD_a2/Backups/PocketID';
    }

    $existing = is_dir($folder) ? $folder : dirname($folder);

    if (!is_dir($existing) || !preg_match('#^/(mnt/HD|mnt/USB)/#', realpath($existing).'/')) {
        return 'No such folder (its parent folder must exist): '.$folder;
    }

    return '';
}

if (PHP_SAPI === 'cli' && isset($argv[0]) && realpath($argv[0]) === __FILE__) {
    if (!isset($argv[1], $argv[2]) || $argv[1] !== 'url' || !is_dir($argv[2])) {
        fwrite(STDERR, "Usage: php pocketid.php url <apps path>\n");

        exit(2);
    }

    $site = manage_nginx_site($argv[2], POCKETID_TARGET);

    echo rtrim($site['url'], '/');
}
