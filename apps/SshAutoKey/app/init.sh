#!/bin/sh
. "$1/helpers.sh" "$0" "$1"
set -eu
umask 077
DATA_DIR="${APPS_PATH}/_SshAutoKey"
[ ! -L "$DATA_DIR" ] || exit 1
mkdir -p "$DATA_DIR"
chown root:root "$DATA_DIR"
chmod 700 "$DATA_DIR"
if [ ! -f "$DATA_DIR/admin.json" ] && [ ! -f "$DATA_DIR/setup-token" ]; then
    php -r 'echo bin2hex(random_bytes(32)), PHP_EOL;' > "$DATA_DIR/setup-token" || { rm -f "$DATA_DIR/setup-token"; exit 1; }
    chmod 600 "$DATA_DIR/setup-token"
fi
[ -f "$APP_PATH/web/index.php" ] && [ -f "$APP_PATH/lib/auth.php" ] || exit 1
[ ! -L "$APP_WEB_PATH" ] || exit 1
chown -R root:root "$APP_PATH"
find "$APP_PATH" -type d -exec chmod 755 {} \;
find "$APP_PATH" -type f -exec chmod 644 {} \;
for script in "$APP_PATH"/*.sh; do chmod 755 "$script"; done
umask 022
mkdir -p "$APP_WEB_PATH"
ln -sf "$APP_PATH/web/index.php" "$APP_WEB_PATH/index.php"
ln -sf "$APP_PATH/web/logo.svg" "$APP_WEB_PATH/logo.svg"
log "SshAutoKey web path and private storage initialized"
