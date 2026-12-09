#!/bin/sh
# Runs μTube (a private YouTube front end) as its own user. The Nginx app serves it at https://utube.<its domain> - by
# default (LISTEN=local, when the Nginx app is installed) only that way: it then listens on the NAS itself only
# (127.0.0.1). With LISTEN=all it's also at http://<nas-ip>:8105 on the local network. Its data (database, backups) is
# in the persistent path (Nas_Prog/_utube/data - kept across reinstalls). SABR's PO tokens come from the Stealth
# Browser recipe on this NAS (POTOKEN=stealth: its port and token read from its .env at each start), another browser
# service (POTOKEN=other) or μTube's built-in minter (POTOKEN=none):
#   utube_ctl.sh setup             - create its user, folders and settings (where missing)
#   utube_ctl.sh start             - start it (on port 8105), checking that it's answering
#   utube_ctl.sh stop              - stop it
#   utube_ctl.sh restart           - stop, then start
#   utube_ctl.sh potoken on|off    - use the Stealth Browser for PO tokens, or the built-in minter; restarts it
#   utube_ctl.sh doctor            - μTube's own check of its setup and access to YouTube
#   utube_ctl.sh setup-code        - print the first-run setup code (while no admin exists)
#   utube_ctl.sh nginx             - rewrite the Nginx app's sites (its own comes from its nginx.json), and reload it
#   utube_ctl.sh daily             - keep its log small

APP_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "${APP_PATH}")"
DATA_PATH="${APPS_PATH}/_utube"
BIN="${APP_PATH}/binaries"
STORE_PATH="${DATA_PATH}/data"
SETTINGS_FILE="${DATA_PATH}/settings"
APP_LOG="${DATA_PATH}/utube.log"
STEALTH_DATA="${APPS_PATH}/_stealth-browser"
PID_FILE=/var/run/utube.pid
PORT=8105
# Its own user and group (created if missing): the IDs used when creating them
UTUBE_ID=498
LOG=/tmp/debug_apkg

# Writes a line to the NAS's app log (/tmp/debug_apkg), with the time and the script's name, and prints it.
#
# $* The line
#
# Prints the line
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') utube/utube_ctl.sh $*" >> ${LOG}
    echo "$*"
}

# A setting from the app's settings file (KEY=value lines, written by its management page).
#
# $1 name    The setting (e.g. LISTEN)
# $2 default What to print if it isn't set
#
# Prints its value, or the default
setting() {
    local value

    value="$(sed -n "s/^$1=//p" "${SETTINGS_FILE}" 2>/dev/null | head -n 1)"
    echo "${value:-$2}"
}

# Sets one setting in the app's settings file (root's only).
#
# $1 name  The setting (e.g. POTOKEN)
# $2 value Its value (one line)
#
# Returns 0 once written
set_setting() {
    { grep -v "^$1=" "${SETTINGS_FILE}" 2>/dev/null; printf '%s=%s\n' "$1" "$2"; } > "${SETTINGS_FILE}.tmp" \
        && chmod 600 "${SETTINGS_FILE}.tmp" && mv -f "${SETTINGS_FILE}.tmp" "${SETTINGS_FILE}"
}

# A setting from the Stealth Browser recipe's .env (without quotes around it).
#
# $1 name The setting (e.g. PORT)
#
# Prints its value, or nothing
stealth_setting() {
    sed -n "s/^$1=//p" "${STEALTH_DATA}/.env" 2>/dev/null | tail -n 1 \
        | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\\(.*\\)'$/\\1/"
}

# Whether μTube is running (its PID file's process).
#
# Returns 0 if it is
running() {
    [ -f "${PID_FILE}" ] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null
}

# The user's ID and group ID, from the NAS's own user list.
#
# Prints them (e.g. 498 498), or nothing if there's no such user
utube_ids() {
    awk -F: '$1 == "utube" { print $3 " " $4 }' /etc/passwd
}

# Creates its user (the NAS's user list is in RAM, so this is redone at every boot), its folders and its settings.
#
# Returns 0 once done
setup() {
    local listen potoken

    grep -q '^utube:' /etc/group || addgroup -g ${UTUBE_ID} utube
    grep -q '^utube:' /etc/passwd \
        || adduser -D -H -h "${STORE_PATH}" -s /bin/false -u ${UTUBE_ID} -G utube utube

    if [ -z "$(utube_ids)" ]; then
        log "Could not create the utube user (are ID ${UTUBE_ID}'s user or group already taken?)"

        return 1
    fi

    # Its folder and settings: root's. Its data folder: its own user's (its database, backups and caches)
    mkdir -p "${STORE_PATH}"
    chown root:root "${DATA_PATH}"
    chmod 755 "${DATA_PATH}"
    chown -R utube:utube "${STORE_PATH}"
    chmod 700 "${STORE_PATH}"

    if [ ! -f "${SETTINGS_FILE}" ]; then
        # Only through the Nginx app - HTTPS - when it's installed; PO tokens from the Stealth Browser if it's there
        listen=all
        [ -d "${APPS_PATH}/nginx" ] && listen=local
        potoken=none
        [ -f "${STEALTH_DATA}/.env" ] && potoken=stealth
        log "creating the default settings: ${SETTINGS_FILE} (LISTEN=${listen}, POTOKEN=${potoken})"
        printf 'LISTEN=%s\nPOTOKEN=%s\nSOURCE_ORDER=direct-first\n' "${listen}" "${potoken}" > "${SETTINGS_FILE}"
    fi

    chmod 600 "${SETTINGS_FILE}"
    touch "${APP_LOG}"
    chmod 600 "${APP_LOG}"
}

# Sets the PO token service's address and token in the environment (for μTube), from the settings.
#
# Returns 0
potoken_env() {
    unset UTUBE_POTOKEN_SERVICE UTUBE_POTOKEN_SERVICE_TOKEN

    case "$(setting POTOKEN none)" in
        stealth)
            if [ -f "${STEALTH_DATA}/.env" ]; then
                export UTUBE_POTOKEN_SERVICE="http://127.0.0.1:$(stealth_setting PORT)"
                export UTUBE_POTOKEN_SERVICE_TOKEN="$(stealth_setting API_TOKEN)"
            else
                log 'the Stealth Browser recipe is not installed: PO tokens from the built-in minter'
            fi
            ;;
        other)
            export UTUBE_POTOKEN_SERVICE="$(setting POTOKEN_URL)"
            export UTUBE_POTOKEN_SERVICE_TOKEN="$(setting POTOKEN_TOKEN)"
            ;;
    esac

    [ -n "${UTUBE_POTOKEN_SERVICE_TOKEN}" ] || unset UTUBE_POTOKEN_SERVICE_TOKEN

    return 0
}

# Sets μTube's other settings in the environment (none on its command line, where any user could read them).
#
# Returns 0
utube_env() {
    local order

    export UTUBE_PORT=${PORT}
    export UTUBE_HOST=127.0.0.1
    [ "$(setting LISTEN local)" = all ] && export UTUBE_HOST=0.0.0.0
    export UTUBE_DATA_DIR="${STORE_PATH}"
    order="$(setting SOURCE_ORDER direct-first)"
    [ "${order}" = sabr-first ] || order=direct-first
    export UTUBE_SOURCE_ORDER="${order}"
    potoken_env
}

# Waits (up to 30 seconds) for it to answer, while it's still running - not something else on the port.
#
# Returns 0 once it answers
wait_up() {
    local waited=0

    while [ ${waited} -lt 30 ]; do
        running || return 1
        curl -s -m 2 "http://127.0.0.1:${PORT}/healthz" 2>/dev/null | grep -q '"app":"utube"' && return 0
        sleep 1
        waited=$((waited + 1))
    done

    return 1
}

# Starts it as its own user, in the background (its output in its log).
#
# Returns 0 once it answers
start() {
    if running; then
        log "μTube is already running with PID: $(cat ${PID_FILE})"

        return 0
    fi

    setup || return 1

    set -- $(utube_ids)
    utube_env
    log "starting μTube on ${UTUBE_HOST}:${PORT} (PO tokens: ${UTUBE_POTOKEN_SERVICE:-built in})"
    cd "${STORE_PATH}" || return 1
    ( HOME="${STORE_PATH}" exec "${BIN}/utube_runas" "$1" "$2" "${BIN}/utube" ) >> "${APP_LOG}" 2>&1 &
    echo $! > "${PID_FILE}"

    if ! wait_up; then
        log "μTube did not start (see ${APP_LOG}): $(tail -n 2 "${APP_LOG}" 2>/dev/null | tr '\n' ' ')"

        return 1
    fi

    log "μTube started with PID: $(cat ${PID_FILE})"
}

# Stops it: politely first, then (after 10 seconds) by force.
#
# Returns 0 once stopped
stop() {
    local pid waited=0

    if running; then
        pid="$(cat "${PID_FILE}")"
        log "stopping μTube (PID ${pid})"
        kill "${pid}"

        while kill -0 "${pid}" 2>/dev/null; do
            if [ ${waited} -ge 10 ]; then
                kill -9 "${pid}" 2>/dev/null
                break
            fi

            sleep 1
            waited=$((waited + 1))
        done
    fi

    rm -f "${PID_FILE}"
}

# Sets where its PO tokens come from (the Stealth Browser recipe's, or the built-in minter), then restarts it.
#
# $1 which on (the Stealth Browser on this NAS) or off (the built-in minter)
#
# Returns 0 once μTube runs with it
potoken() {
    local which

    case "$1" in
        on|stealth) which=stealth ;;
        off|none) which=none ;;
        *)
            echo 'Usage: utube_ctl.sh potoken on|off' >&2

            return 1
            ;;
    esac

    setup || return 1
    set_setting POTOKEN "${which}" || return 1
    log "its PO tokens now come from: ${which}"
    stop
    start
}

# Runs μTube's own check (its data folder, database, workers, PO token service and access to YouTube), as its user and
# with its settings.
#
# Prints its report; returns its exit status
doctor() {
    setup > /dev/null || return 1

    set -- $(utube_ids)
    utube_env
    cd "${STORE_PATH}" || return 1
    HOME="${STORE_PATH}" "${BIN}/utube_runas" "$1" "$2" "${BIN}/utube" --doctor 2>&1 \
        | grep -v ' INFO  \[db\] applied database migration'
}

# The first-run setup code (to create the first admin), from its log - only while μTube says no admin exists yet.
#
# Prints it, or nothing
setup_code() {
    curl -s -m 3 "http://127.0.0.1:${PORT}/api/v1/instance" 2>/dev/null | grep -q '"setupRequired":true' || return 0
    sed -n 's/.*create the first admin with setup code \([A-Z0-9]*\).*/\1/p' "${APP_LOG}" 2>/dev/null | tail -n 1
}

# Its site in the Nginx app: the Nginx app finds it by its folder (its nginx.json), so rewrite its sites and reload it.
#
# Returns 0 (with or without the Nginx app)
nginx_site() {
    local nginx_app="${APPS_PATH}/nginx"
    local php

    if [ -f "${nginx_app}/lib/sites.php" ] && [ -d "${APPS_PATH}/_nginx/sites" ]; then
        # The NAS's php, wherever it's called from - e.g. the page, with a short PATH
        php="$(PATH="/usr/bin:/bin:/usr/local/bin:${PATH}" command -v php)"
        "${php:-php}" "${nginx_app}/lib/sites.php" generate "${APPS_PATH}/_nginx" \
            && sh "${nginx_app}/nginx_ctl.sh" reload > /dev/null 2>&1
    fi

    return 0
}

# Keeps its log under 1MB (the previous part is kept as utube.log.1).
#
# Returns 0
rotate_log() {
    if [ "$(wc -c < "${APP_LOG}" 2>/dev/null || echo 0)" -gt 1048576 ]; then
        cp "${APP_LOG}" "${APP_LOG}.1" && : > "${APP_LOG}"
        chmod 600 "${APP_LOG}.1"
    fi

    return 0
}

case "$1" in
    setup) setup ;;
    start) start ;;
    stop) stop ;;
    restart)
        stop
        start
        ;;
    potoken) potoken "$2" ;;
    doctor) doctor ;;
    setup-code) setup_code ;;
    nginx) nginx_site ;;
    daily) rotate_log ;;
    *)
        echo "Usage: $0 setup|start|stop|restart|potoken on|off|doctor|setup-code|nginx|daily" >&2

        exit 1
        ;;
esac
