#!/bin/sh
# Runs Buggregator (which catches what programs send while they're developed: SMS messages, emails, errors, logs,
# dumps, HTTP requests) as its own user, behind a login: buggregator_front starts it, and asks for the user name and
# password on the app's page before showing its interface, while programs send to it without one. Its data is in the
# persistent path (Nas_Prog/_buggregator - kept across reinstalls):
#   buggregator_ctl.sh setup         - create its user, folders, settings and password (where missing)
#   buggregator_ctl.sh start         - start it, checking that it's answering
#   buggregator_ctl.sh stop          - stop it
#   buggregator_ctl.sh restart       - stop, then start
#   buggregator_ctl.sh set-password  - a new password, read from the input (one line): Buggregator restarts
#   buggregator_ctl.sh nginx         - rewrite the Nginx app's sites (its own comes from its nginx.json), and reload it
#   buggregator_ctl.sh daily         - keep its log small
#
# Its ports: 8111 (its interface, and everything sent over HTTP), 1027 (emails), 9912 (Symfony's VarDumper) and 9913
# (Monolog) - on the local network, or with LISTEN=local on the NAS itself only. Behind them, always on the NAS itself
# only: 8112 (Buggregator, without the login) and 8113 (its HTTP proxy, which can't be turned off)

APP_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "${APP_PATH}")"
DATA_PATH="${APPS_PATH}/_buggregator"
# Its database and attachments: its user's
STATE_PATH="${DATA_PATH}/data"
BIN="${APP_PATH}/binaries"
SETTINGS_FILE="${DATA_PATH}/settings"
PASSWORD_FILE="${DATA_PATH}/password"
# Settings of Buggregator's own that the page doesn't have (webhooks, mock rules...), if the user makes this file
CONFIG_FILE="${DATA_PATH}/buggregator.yaml"
APP_LOG="${DATA_PATH}/buggregator.log"
PID_FILE=/var/run/buggregator.pid
PORT=8111
INNER_PORT=8112
PROXY_PORT=8113
# Its own user and group (created if missing): the IDs used when creating them
BUGGREGATOR_ID=496
LOG=/tmp/debug_apkg

# Writes a line to the NAS's app log (/tmp/debug_apkg), with the time and the script's name, and prints it.
#
# $* The line
#
# Prints the line
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') buggregator/buggregator_ctl.sh $*" >> ${LOG}
    echo "$*"
}

# A setting from the app's settings file (KEY=value lines, written by its management page).
#
# $1 name    The setting (e.g. LISTEN)
# $2 default What to print if it isn't set
#
# Prints its value, or the default
setting() {
    value="$(sed -n "s/^$1=//p" "${SETTINGS_FILE}" 2>/dev/null | head -n 1)"
    echo "${value:-$2}"
}

# Whether the app's process is running (its PID file's process).
#
# Returns 0 if it is
running() {
    [ -f "${PID_FILE}" ] && kill -0 "$(cat "${PID_FILE}")" 2>/dev/null
}

# The user's ID and group ID, from the NAS's own user list.
#
# Prints them (e.g. 496 496), or nothing if there's no such user
buggregator_ids() {
    awk -F: '$1 == "buggregator" { print $3 " " $4 }' /etc/passwd
}

# Saves a password (from the input, one line) in a file only root can read.
#
# Returns 0 once it's saved
save_password() {
    password="$(head -n 1 | tr -d '\r\n')"

    case "${password}" in
        ''|*[[:cntrl:]]*)
            log 'Passwords are visible characters only (no control characters)'

            return 1
            ;;
    esac

    (umask 077 && printf '%s\n' "${password}" > "${PASSWORD_FILE}.tmp") \
        && mv -f "${PASSWORD_FILE}.tmp" "${PASSWORD_FILE}"
}

# Creates its user (the NAS's user list is in RAM, so this is redone at every boot), folders, default settings and
# password.
#
# Returns 0 once done
setup() {
    grep -q '^buggregator:' /etc/group || addgroup -g ${BUGGREGATOR_ID} buggregator
    grep -q '^buggregator:' /etc/passwd \
        || adduser -D -H -h /nonexistent -s /bin/false -u ${BUGGREGATOR_ID} -G buggregator buggregator

    if [ -z "$(buggregator_ids)" ]; then
        log "Could not create the buggregator user (are ID ${BUGGREGATOR_ID}'s user or group already taken?)"

        return 1
    fi

    set -- $(buggregator_ids)

    # The settings, password and log: root's. Its database, attachments and temporary files: its user's
    mkdir -p "${STATE_PATH}/attachments" "${STATE_PATH}/tmp"
    chown root:root "${DATA_PATH}"
    chmod 711 "${DATA_PATH}"
    chown -R "$1:$2" "${STATE_PATH}"
    chmod 700 "${STATE_PATH}"

    if [ ! -f "${SETTINGS_FILE}" ]; then
        log "creating the default settings: ${SETTINGS_FILE}"
        printf 'LISTEN=all\nKEEP_DAYS=30\nMAX_MB=512\nLOCAL_REQUESTS=0\n' > "${SETTINGS_FILE}"
    fi

    chmod 600 "${SETTINGS_FILE}"

    if [ ! -s "${PASSWORD_FILE}" ]; then
        log "generating the password for its interface (shown on the app's page)"
        tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 20 | save_password || return 1
    fi

    touch "${APP_LOG}"
    chmod 600 "${APP_LOG}"
}

# Waits (up to 60 seconds) for both to answer, while they're still running - not something else on their ports.
#
# Returns 0 once they answer
wait_up() {
    waited=0

    while [ ${waited} -lt 60 ]; do
        running || return 1

        if curl -s -m 2 "http://127.0.0.1:${INNER_PORT}/api/version" 2>/dev/null | grep -q '"version"' \
            && curl -s -m 2 -D - -o /dev/null "http://127.0.0.1:${PORT}/" 2>/dev/null \
                | grep -qi 'realm="Buggregator"'; then
            return 0
        fi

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
        log "Buggregator is already running with PID: $(cat ${PID_FILE})"

        return 0
    fi

    setup || return 1

    # What a crash left behind (its VarDumper reader is unpacked there at each start)
    rm -rf "${STATE_PATH:?}/tmp/"*

    address=0.0.0.0
    [ "$(setting LISTEN all)" = local ] && address=127.0.0.1

    # Where its own requests may go (a captured request sent again, mock rules that forward, OpenAPI imports, the source
    # of a JavaScript error): not to the NAS itself or the local network, unless the page allows it
    requests=public
    sources=off

    if [ "$(setting LOCAL_REQUESTS 0)" = 1 ]; then
        requests=any
        sources=private
    fi

    keep_days="$(setting KEEP_DAYS 30)"
    max_age=''
    [ "${keep_days}" = 0 ] || max_age="${keep_days}d"

    set -- $(buggregator_ids) "${address}:${PORT}" "127.0.0.1:${INNER_PORT}" "${BIN}/buggregator"

    if [ -f "${CONFIG_FILE}" ]; then
        chown "root:$2" "${CONFIG_FILE}"
        chmod 640 "${CONFIG_FILE}"
        set -- "$@" -config "${CONFIG_FILE}"
    fi

    log "starting Buggregator on ${address}:${PORT}"
    cd "${STATE_PATH}" || return 1

    # The password goes in the environment (only its user and root can read that), not on its command line. The names
    # it's opened by aren't checked (ALLOWED_HOSTS): a page elsewhere doesn't have the login
    (
        export BUGGREGATOR_PASSWORD="$(sed -n 1p "${PASSWORD_FILE}")"
        export HOME="${STATE_PATH}" TMPDIR="${STATE_PATH}/tmp" GOMEMLIMIT=384MiB
        export HTTP_ADDR="127.0.0.1:${INNER_PORT}" PROXY_ADDR="127.0.0.1:${PROXY_PORT}" ALLOWED_HOSTS='*'
        export SMTP_ADDR="${address}:1027" VAR_DUMPER_ADDR="${address}:9912" MONOLOG_ADDR="${address}:9913"
        export OTLP_GRPC_ADDR=off OTLP_HTTP_ADDR=off UPDATE_CHECK_ENABLED=false UPDATE_SELF=off
        export DATABASE_DSN="file:${STATE_PATH}/buggregator.db?_pragma=journal_mode(WAL)&_pragma=busy_timeout(10000)"
        export STORAGE_MODE=filesystem STORAGE_PATH="${STATE_PATH}/attachments"
        export RETENTION_MAX_AGE="${max_age}" RETENTION_MAX_SIZE_MB="$(setting MAX_MB 512)"
        export HTTP_REPLAY="${requests}" MOCKS_PROXY_TO="${requests}" MOCKS_OPENAPI_FETCH="${requests}"
        export SENTRY_SOURCE_FETCH="${sources}"
        exec "${BIN}/buggregator_front" "$@"
    ) >> "${APP_LOG}" 2>&1 < /dev/null &
    echo $! > "${PID_FILE}"

    if ! wait_up; then
        log "Buggregator did not start (see ${APP_LOG}): $(tail -n 2 "${APP_LOG}" 2>/dev/null | tr '\n' ' ')"
        stop

        return 1
    fi

    log "Buggregator started with PID: $(cat ${PID_FILE})"
}

# Stops it (its login stops Buggregator too), waiting for up to 12 seconds before ending it.
#
# Returns 0
stop() {
    if running; then
        pid="$(cat "${PID_FILE}")"
        log "stopping Buggregator (PID ${pid})"
        kill "${pid}"
        waited=0

        while kill -0 "${pid}" 2>/dev/null; do
            if [ ${waited} -ge 12 ]; then
                kill -9 "${pid}" 2>/dev/null
                break
            fi

            sleep 1
            waited=$((waited + 1))
        done
    fi

    rm -f "${PID_FILE}"

    return 0
}

# Its site in the Nginx app: the Nginx app finds it by its folder (its nginx.json), so rewrite its sites and reload it.
#
# Returns 0 (with or without the Nginx app)
nginx_site() {
    nginx_app="${APPS_PATH}/nginx"

    if [ -f "${nginx_app}/lib/sites.php" ] && [ -d "${APPS_PATH}/_nginx/sites" ]; then
        # The NAS's php, wherever it's called from - e.g. the page, with a short PATH
        php="$(PATH="/usr/bin:/bin:/usr/local/bin:${PATH}" command -v php)"
        "${php:-php}" "${nginx_app}/lib/sites.php" generate "${APPS_PATH}/_nginx" \
            && sh "${nginx_app}/nginx_ctl.sh" reload > /dev/null 2>&1
    fi

    return 0
}

# Keeps its log under 5MB (the previous part is kept as buggregator.log.1).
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
    set-password)
        setup > /dev/null && save_password || exit 1
        stop
        start
        ;;
    nginx) nginx_site ;;
    daily) rotate_log ;;
    *)
        echo "Usage: $0 setup|start|stop|restart|set-password|nginx|daily" >&2

        exit 1
        ;;
esac
