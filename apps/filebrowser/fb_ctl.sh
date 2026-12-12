#!/bin/sh
# Runs FileBrowser Quantum (a file manager for the shares, in the web browser) as its own user. The Nginx app serves it
# at https://filebrowser.<its domain> - by default (LISTEN=local, when the Nginx app is installed) only that way: it
# then listens on the NAS itself only (127.0.0.1). With LISTEN=all it's also at http://<nas-ip>:8110 on the local
# network. Its data is in the persistent path (Nas_Prog/_filebrowser - kept across reinstalls):
#   fb_ctl.sh setup               - create its user, folders and default settings (where missing)
#   fb_ctl.sh start               - write its configuration from the settings, then start it (on port 8110), checking
#                                   that it's answering - the first time, it makes its admin account
#   fb_ctl.sh stop                - stop it
#   fb_ctl.sh restart             - stop, then start
#   fb_ctl.sh password            - a new password for its admin account (given on the standard input): FileBrowser
#                                   restarts
#   fb_ctl.sh check-folder <path> - whether its user can read and write a folder (exit status 0: both, 1: read only, 2:
#                                   neither)
#   fb_ctl.sh nginx               - rewrite the Nginx app's sites (its own comes from its nginx.json), and reload it
#   fb_ctl.sh daily               - keep its log small
#
# Its user's group is the NAS's share group (which every NAS user is in, and which owns what's copied over SMB): files
# it creates in the shares are writable by that group, so they can be changed over SMB too, and the other way round

APP_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "${APP_PATH}")"
DATA_PATH="${APPS_PATH}/_filebrowser"
# Its database, caches and thumbnails: its user's
STATE_PATH="${DATA_PATH}/data"
BIN="${APP_PATH}/binaries"
# Its configuration (written from the settings): in a folder of its own, as FileBrowser reads every file in that folder
CONFIG_FILE="${DATA_PATH}/config/config.yaml"
PASSWORD_FILE="${DATA_PATH}/admin_password"
APP_LOG="${DATA_PATH}/filebrowser.log"
PID_FILE=/var/run/filebrowser.pid
PORT=8110
# Its own user (created if missing): the ID used when creating it. Its group is the NAS's share group if there is one
FB_ID=497
LOG=/tmp/debug_apkg
# The NAS's php, wherever it's called from - e.g. the page, with a short PATH
PATH="${PATH}:/usr/bin:/bin:/usr/local/bin"

# Writes a line to the NAS's app log (/tmp/debug_apkg), with the time and the script's name, and prints it.
#
# $* The line
#
# Prints the line
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') filebrowser/fb_ctl.sh $*" >> ${LOG}
    echo "$*"
}

# Whether the app's process is running (its PID file's process).
#
# Returns 0 if it is
running() {
    [ -f "${PID_FILE}" ] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null
}

# The user's ID and group ID, from the NAS's own user list.
#
# Prints them (e.g. 497 1000), or nothing if there's no such user
fb_ids() {
    awk -F: '$1 == "filebrowser" { print $3 " " $4 }' /etc/passwd
}

# Runs FileBrowser's own command line as its user, with its configuration (e.g. user set admin --password).
#
# $@ Its arguments
#
# Returns its exit status
fb_cli() {
    local ids

    ids="$(fb_ids)"
    (cd "${STATE_PATH}" && HOME="${STATE_PATH}" exec "${BIN}/fb_runas" ${ids} "${BIN}/filebrowser" \
        -c "${CONFIG_FILE}" "$@")
}

# A random password: 20 letters and digits.
#
# Prints it
new_password() {
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 20
}

# Creates its user (the NAS's user list is in RAM, so this is redone at every boot), in the share group - or its own
# group, on a NAS without one - its folders and its default settings.
#
# Returns 0 once done
setup() {
    if ! grep -q '^filebrowser:' /etc/passwd; then
        group=share

        if ! grep -q '^share:' /etc/group; then
            group=filebrowser
            grep -q '^filebrowser:' /etc/group || addgroup -g ${FB_ID} filebrowser
        fi

        adduser -D -H -h /nonexistent -s /bin/false -u ${FB_ID} -G "${group}" filebrowser
    fi

    if [ -z "$(fb_ids)" ]; then
        log "Could not create the filebrowser user (is ID ${FB_ID} already taken?)"

        return 1
    fi

    set -- $(fb_ids)

    # The settings, configuration, admin password and log: root's. Its database and caches: its user's
    mkdir -p "${STATE_PATH}/empty" "${DATA_PATH}/config"
    chown root:root "${DATA_PATH}" "${DATA_PATH}/config"
    chmod 711 "${DATA_PATH}"
    chmod 755 "${DATA_PATH}/config"
    chown -R "$1:$2" "${STATE_PATH}"
    chmod 700 "${STATE_PATH}"

    if ! php "${APP_PATH}/lib/fb.php" default "${DATA_PATH}"; then
        log "Could not write the default settings: ${DATA_PATH}/settings.json"

        return 1
    fi

    touch "${APP_LOG}"
    chmod 600 "${APP_LOG}"
}

# Waits (up to 60 seconds) for it to answer, while it's still running - not something else on the port.
#
# Returns 0 once it answers
wait_up() {
    waited=0

    while [ ${waited} -lt 60 ]; do
        running || return 1
        curl -s -m 2 "http://127.0.0.1:${PORT}/health" 2>/dev/null | grep -q '"ok"' && return 0
        sleep 1
        waited=$((waited + 1))
    done

    return 1
}

# The first time: its admin account (admin), with a password only this app knows - FileBrowser would otherwise make one
# with a password it prints in its log. FileBrowser asks a new account for a new password at its first login, so that's
# done here too, once it's running: the page then shows the password that works.
#
# Returns 0 once there's an admin account
claim_prepare() {
    [ -f "${PASSWORD_FILE}" ] && return 0

    first="$(new_password)"

    if ! printf '%s' "${first}" | fb_cli user set admin --password --admin >> "${APP_LOG}" 2>&1; then
        log "Could not make FileBrowser's admin account (see ${APP_LOG})"

        return 1
    fi

    CLAIM_PASSWORD="${first}"
}

# The first time, once it's running: its admin account's first login, which sets the password kept for the page.
#
# Returns 0 once done
claim_finish() {
    [ -n "${CLAIM_PASSWORD}" ] || return 0

    password="$(new_password)"
    body="{\"password\":\"${password}\",\"passwordConfirm\":\"${password}\"}"
    status="$(curl -s -m 10 -o /dev/null -w '%{http_code}' -X POST -H "X-Password: ${CLAIM_PASSWORD}" \
        -H 'Content-Type: application/json' -d "${body}" \
        "http://127.0.0.1:${PORT}/api/auth/password/change-required?username=admin")"

    # (If FileBrowser didn't take it, the first password still works - it then asks for a new one at the first login)
    if [ "${status}" != 200 ]; then
        log "FileBrowser did not take the admin account's password (HTTP ${status}): keeping its first one"
        password="${CLAIM_PASSWORD}"
    fi

    (umask 077 && printf '%s\n' "${password}" > "${PASSWORD_FILE}")
    log "made FileBrowser's admin account (admin): its password is on the app's page"
    CLAIM_PASSWORD=''
}

# Starts it as its own user, in the background (its output in its log), on the NAS itself or on every address.
#
# Returns 0 once it answers
start() {
    if running; then
        log "FileBrowser Quantum is already running with PID: $(cat ${PID_FILE})"

        return 0
    fi

    setup || return 1

    if ! error="$(php "${APP_PATH}/lib/fb.php" config "${DATA_PATH}" 2>&1)"; then
        log "Could not write FileBrowser's configuration: ${error}"

        return 1
    fi

    claim_prepare || return 1

    set -- $(fb_ids)
    log "starting FileBrowser Quantum on port ${PORT}"
    cd "${STATE_PATH}" || return 1

    # Files it makes can be changed by the share group too (over SMB)
    ( umask 002 && HOME="${STATE_PATH}" exec "${BIN}/fb_runas" "$1" "$2" "${BIN}/filebrowser" -c "${CONFIG_FILE}" ) \
        >> "${APP_LOG}" 2>&1 &
    echo $! > "${PID_FILE}"

    if ! wait_up; then
        log "FileBrowser Quantum did not start (see ${APP_LOG}): $(tail -n 2 "${APP_LOG}" 2>/dev/null | tr '\n' ' ')"

        return 1
    fi

    claim_finish
    log "FileBrowser Quantum started with PID: $(cat ${PID_FILE})"
}

# Stops it: politely first, then (after 20 seconds) by force.
#
# Returns 0 once stopped
stop() {
    if running; then
        pid="$(cat "${PID_FILE}")"
        log "stopping FileBrowser Quantum (PID ${pid})"
        kill "${pid}"
        waited=0

        while kill -0 "${pid}" 2>/dev/null; do
            if [ ${waited} -ge 20 ]; then
                log 'FileBrowser Quantum did not stop within 20 seconds, killing it'
                kill -9 "${pid}" 2>/dev/null
                break
            fi

            sleep 1
            waited=$((waited + 1))
        done
    fi

    rm -f "${PID_FILE}"
}

# A new password for its admin account (admin, an admin again if it was changed - and its two-factor login off), read
# from the standard input: FileBrowser keeps its accounts in memory, so it's stopped meanwhile, then started again.
#
# Returns 0 once it's in use
set_password() {
    password="$(cat)"

    if [ -z "${password}" ]; then
        echo 'No password given' >&2

        return 1
    fi

    setup || return 1
    php "${APP_PATH}/lib/fb.php" config "${DATA_PATH}" || return 1
    stop

    if ! printf '%s' "${password}" | fb_cli user set admin --password --admin >> "${APP_LOG}" 2>&1; then
        log "Could not set the admin account's password (see ${APP_LOG})"
        start > /dev/null

        return 1
    fi

    (umask 077 && printf '%s\n' "${password}" > "${PASSWORD_FILE}")
    log "set a new password for FileBrowser's admin account"
    start
}

# Whether its user can read (and list) a folder, and write to it.
#
# $1 path The folder
#
# Returns 0 if both, 1 if it can only read it, 2 if neither
check_folder() {
    set -- $(fb_ids) "$1"
    [ -d "$3" ] && "${BIN}/fb_runas" "$1" "$2" /bin/ls "$3" > /dev/null 2>&1 || return 2
    "${BIN}/fb_runas" "$1" "$2" /bin/sh -c 'test -w "$1" && test -x "$1"' sh "$3" || return 1
}

# Its site in the Nginx app: the Nginx app finds it by its folder (its nginx.json), so rewrite its sites and reload it.
#
# Returns 0 (with or without the Nginx app)
nginx_site() {
    nginx_app="${APPS_PATH}/nginx"

    if [ -f "${nginx_app}/lib/sites.php" ] && [ -d "${APPS_PATH}/_nginx/sites" ]; then
        php "${nginx_app}/lib/sites.php" generate "${APPS_PATH}/_nginx" \
            && sh "${nginx_app}/nginx_ctl.sh" reload > /dev/null 2>&1
    fi

    return 0
}

# Keeps its log under 5MB (the previous part is kept as filebrowser.log.1).
#
# Returns 0
rotate_log() {
    if [ "$(wc -c < "${APP_LOG}" 2>/dev/null || echo 0)" -gt 5242880 ]; then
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
    password) set_password ;;
    check-folder) setup > /dev/null && check_folder "$2" ;;
    nginx) nginx_site ;;
    daily) rotate_log ;;
    *)
        echo "Usage: $0 setup|start|stop|restart|password|check-folder <path>|nginx|daily" >&2

        exit 1
        ;;
esac
