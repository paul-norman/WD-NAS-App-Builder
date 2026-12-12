#!/bin/sh
. "$1/helpers.sh" "$0" "$1"
set -eu
[ "$APP_WEB_PATH" = /var/www/SshAutoKey ] || exit 1
[ ! -L "$APP_WEB_PATH" ] || exit 1
rm -f "$APP_WEB_PATH/index.php" "$APP_WEB_PATH/logo.svg"
if [ -d "$APP_WEB_PATH" ]; then rmdir "$APP_WEB_PATH"; fi
log "SshAutoKey web path removed"
