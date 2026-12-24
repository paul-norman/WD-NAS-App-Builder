<?php
require_once dirname(__DIR__).'/manage/manage_helpers.php';

// Buggregator's addresses: the one everything uses (through its login), and its own behind it (on the NAS itself only)
const BUGGREGATOR_TARGET = 'http://127.0.0.1:8111';
const BUGGREGATOR_INNER  = 'http://127.0.0.1:8112';

/**
 * The settings, as saved (or the defaults for what's missing).
 *
 * @param string $file The settings file (KEY=value lines)
 *
 * @return array{ LISTEN: string, KEEP_DAYS: string, MAX_MB: string, LOCAL_REQUESTS: string } The settings
 */
function buggregator_settings(string $file): array
{
    $text  = (string)@file_get_contents($file);
    $value = function (string $name, string $default) use ($text): string {
        return preg_match('/^'.$name.'=(.+)$/m', $text, $m) ? trim($m[1]) : $default;
    };

    return [
        'LISTEN'         => $value('LISTEN', 'all'),
        'KEEP_DAYS'      => $value('KEEP_DAYS', '30'),
        'MAX_MB'         => $value('MAX_MB', '512'),
        'LOCAL_REQUESTS' => $value('LOCAL_REQUESTS', '0'),
    ];
}
