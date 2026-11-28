#!/bin/sh
. "$1/helpers.sh" "$0" "$1"
set -eu
umask 077
DATA_DIR="${APPS_PATH}/_SshAutoKey"
[ ! -L "$DATA_DIR" ] || exit 1
mkdir -p "$DATA_DIR"
chown root:root "$DATA_DIR"
chmod 700 "$DATA_DIR"
# Web initialization will be added with the authenticated frontend.
log "SshAutoKey private storage initialized"
