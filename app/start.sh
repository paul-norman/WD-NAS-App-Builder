#!/bin/sh
# WD passes the installed application path as argument 1.
set -eu
umask 077
APP_PATH=${1:?Missing application path}
# Diagnostic worker only; archive restoration will be added separately.
/bin/sh "$APP_PATH/boot_restore.sh" </dev/null >/dev/null 2>&1 &
exit 0
