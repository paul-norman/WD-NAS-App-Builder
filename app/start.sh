#!/bin/sh
set -eu
umask 077
APP_PATH=${1:?Missing application path}
DATA_DIR="$(dirname "$APP_PATH")/_SshAutoKey"
[ -d "$DATA_DIR" ] && [ ! -L "$DATA_DIR" ] || exit 1
rm -f "$DATA_DIR/disabled"
nohup /bin/sh "$APP_PATH/boot_restore.sh" </dev/null >/dev/null 2>&1 &
exit 0
