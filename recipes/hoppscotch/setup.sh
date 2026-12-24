#!/bin/sh
# Sets Hoppscotch up on the NAS (with the Docker and Nginx apps installed): run from this folder, e.g.
#     sh /mnt/HD/HD_a2/Public/hoppscotch/setup.sh
#
# The first time, it creates /mnt/HD/HD_a2/Nas_Prog/_hoppscotch/.env from example.env (with generated secrets) and
# stops, for the email settings to be filled in there. Run again, it copies compose.yaml next to it, starts Hoppscotch,
# sets up the admin's account and its emails (hooks/configure.sh) and adds its site to the Nginx app
# (https://hoppscotch.<domain>). Running it again is safe (e.g. after changing .env).
# (It's the manual way: the Store app installs recipes from recipe.json, with a wizard - see store/SPEC.md)

set -e

RECIPE_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH=/mnt/HD/HD_a2/Nas_Prog
PROJECT="${APPS_PATH}/_hoppscotch"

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

if [ ! -f "${APPS_PATH}/nginx/lib/sites.php" ]; then
    echo 'Hoppscotch is reached through the Nginx app: install it first'

    exit 1
fi

mkdir -p "${PROJECT}"
chmod 700 "${PROJECT}"

if [ ! -f "${PROJECT}/.env" ]; then
    ( umask 077; sed -e "s/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=$(secret 32)/" \
        -e "s/^DATA_ENCRYPTION_KEY=.*/DATA_ENCRYPTION_KEY=$(secret 32)/" \
        "${RECIPE_PATH}/example.env" > "${PROJECT}/.env" )
    echo "Created ${PROJECT}/.env: fill in your email address and mail server there, then run this again"

    exit 0
fi

if [ "$(setting ADMIN_EMAIL)" = you@example.com ] || [ "$(setting SMTP_HOST)" = smtp.example.com ]; then
    echo "Fill in your email address and mail server in ${PROJECT}/.env first"

    exit 1
fi

chmod 600 "${PROJECT}/.env"
cp "${RECIPE_PATH}/compose.yaml" "${PROJECT}/compose.yaml"
mkdir -p "$(setting PG_LOCATION)"

cd "${PROJECT}"
sh "${RECIPE_PATH}/hooks/prepare.sh"
echo 'Starting Hoppscotch'
docker compose pull
docker compose up -d

# The hook runs with .env's variables in its environment (read as values, never run as shell code)
(
    while IFS= read -r line; do
        case "${line}" in
            [A-Z]*=*)
                key="${line%%=*}"
                export "${key}=$(setting "${key}")"
                ;;
        esac
    done < "${PROJECT}/.env"

    sh "${RECIPE_PATH}/hooks/configure.sh"
) || echo 'Not everything could be set up (see above)'

# Its site in the Nginx app - as the Store does for recipe.json's web.nginx
if [ -d "${APPS_PATH}/_nginx/sites" ] \
    && php "${APPS_PATH}/nginx/lib/sites.php" add-app "${APPS_PATH}/_nginx" hoppscotch http://127.0.0.1:3004 \
        Hoppscotch --uploads; then
    sh "${APPS_PATH}/nginx/nginx_ctl.sh" reload > /dev/null 2>&1 \
        || echo "The Nginx app couldn't be reloaded: restart it on its page"
    url="$(php "${APPS_PATH}/nginx/lib/sites.php" url "${APPS_PATH}/_nginx" hoppscotch)" \
        && echo "Hoppscotch is at: ${url}" \
        || echo "Hoppscotch is at hoppscotch.<domain>, once a domain is set on the Nginx app's page"
fi
