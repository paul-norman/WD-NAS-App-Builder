#!/bin/sh
# Wait for WD startup before restoring SSH files.
set -eu
umask 077
nas_ready() {
    [ -f /tmp/boot_finished ] &&
    [ -f /tmp/system_ready ] &&
    [ -f /tmp/load_module_finished ] &&
    [ ! -e /tmp/load_module_start ] &&
    ! pidof system_init >/dev/null 2>&1
}
remaining=300
while ! nas_ready; do
    if [ "$remaining" -eq 0 ]; then
        echo 'NAS readiness timeout' >&2
        exit 1
    fi
    sleep 2
    remaining=$((remaining - 1))
done
exec php "$(dirname "$0")/restore_cli.php" auto
