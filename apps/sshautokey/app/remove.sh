#!/bin/sh
. "$1/helpers.sh" "$0" "$1"
set -eu
[ "${APP_PATH##*/}" = SshAutoKey ] || exit 1
rm -rf "$APP_PATH"
# Private storage is intentionally retained.
