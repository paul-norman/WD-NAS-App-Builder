#!/bin/sh
set -eu
umask 077
APP_PATH=${1:?Missing application path}
DATA_DIR="$(dirname "$APP_PATH")/_SshAutoKey"
[ -d "$DATA_DIR" ] && [ ! -L "$DATA_DIR" ] || exit 1
touch "$DATA_DIR/disabled"
# Let a waiting worker exit, or an active restore finish safely.
exec 9>"$DATA_DIR/worker.lock"
flock -x 9
