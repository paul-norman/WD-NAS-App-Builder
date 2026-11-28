#!/bin/sh
set -eu
umask 077
APP_PATH="$(dirname "$0")"
DATA_DIR="$(dirname "$APP_PATH")/_SshAutoKey"
# Only one waiting worker at a time.
exec 9>"$DATA_DIR/worker.lock"
flock -n 9 || exit 0
nas_ready() {
    [ -f /tmp/boot_finished ] &&
    [ -f /tmp/system_ready ] &&
    [ -f /tmp/load_module_finished ] &&
    [ ! -e /tmp/load_module_start ] &&
    ! pidof system_init >/dev/null 2>&1
}
remaining=300
while ! nas_ready; do
    [ ! -e "$DATA_DIR/disabled" ] || exit 0
    if [ "$remaining" -eq 0 ]; then
        printf '%s auto: NAS readiness timeout\n' "$(date)" > "$DATA_DIR/last-status"
        exit 1
    fi
    sleep 2
    remaining=$((remaining - 1))
done
[ ! -e "$DATA_DIR/disabled" ] || exit 0
exec php "$APP_PATH/restore_cli.php" auto
