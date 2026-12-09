#!/bin/sh
# Sets the Stealth Browser up on the NAS (with the Docker app installed): run from this folder, e.g.
#     sh /mnt/HD/HD_a2/Public/stealth-browser/setup.sh
#
# It copies compose.yaml to /mnt/HD/HD_a2/Nas_Prog/_stealth-browser, creates .env there from example.env (with the
# NAS's time zone and a generated token - only the first time: an existing .env is kept), starts the browser, and has
# the changedetection.io app use it (if it's installed). Running it again is safe (e.g. after changing .env).
# (It's the manual way: the Store app installs recipes from recipe.json, with a wizard - see store/SPEC.md)

set -e

RECIPE_PATH="$(dirname "$(readlink -f "$0")")"
PROJECT=/mnt/HD/HD_a2/Nas_Prog/_stealth-browser

# A setting from .env (without quotes around it).
#
# $1 name The setting
#
# Prints its value
setting() {
    sed -n "s/^$1=//p" "${PROJECT}/.env" | tail -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\\(.*\\)'$/\\1/"
}

# A secret: letters and digits.
#
# $1 length The number of characters
#
# Prints it
secret() {
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"
}

if ! docker compose version > /dev/null 2>&1; then
    echo "Docker (with docker compose) isn't available: install or start the Docker app first"

    exit 1
fi

mkdir -p "${PROJECT}"
chmod 700 "${PROJECT}"
cp "${RECIPE_PATH}/compose.yaml" "${PROJECT}/compose.yaml"

if [ ! -f "${PROJECT}/.env" ]; then
    # The NAS's time zone, as its PHP has it (as the Store finds it - else example.env's)
    zone="$(sed -n 's/^[[:space:]]*date\.timezone[[:space:]]*=[[:space:]]*"\{0,1\}\([A-Za-z0-9_+/-]*\).*/\1/p' \
        /etc/php/php.ini 2>/dev/null | head -n 1)"
    ( umask 077; sed -e "s#^TZ=.*#TZ=${zone:-Europe/London}#" -e "s/^API_TOKEN=.*/API_TOKEN=$(secret 40)/" \
        "${RECIPE_PATH}/example.env" > "${PROJECT}/.env" )
    echo "Created ${PROJECT}/.env"
fi

chmod 600 "${PROJECT}/.env"
cd "${PROJECT}"

echo 'Starting the browser'
docker compose pull
docker compose up -d

# With the settings it uses in the environment, as the Store runs its hooks (read, not run: .env isn't shell code)
PORT="$(setting PORT)" HOST="$(setting HOST)" sh "${RECIPE_PATH}/hooks/post_install.sh"
