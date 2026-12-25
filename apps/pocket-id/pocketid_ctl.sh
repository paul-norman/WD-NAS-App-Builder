#!/bin/sh
# Runs Pocket ID (signing in to apps with passkeys: an OpenID Connect provider) as its own user, with its data in the
# persistent path (Nas_Prog/_pocket-id - kept across reinstalls). It listens on the NAS itself only (127.0.0.1:1411):
# passkeys need HTTPS, so the Nginx app serves it, at https://id.<its domain>.
#   pocketid_ctl.sh setup            - create its user, folders, settings and encryption key (where missing)
#   pocketid_ctl.sh start            - start it, checking that it's answering - the first time, it makes its admin account
#   pocketid_ctl.sh stop             - stop it
#   pocketid_ctl.sh restart          - stop, then start
#   pocketid_ctl.sh link <user>      - print a link that signs a user in once, without a passkey (valid for an hour)
#   pocketid_ctl.sh backup           - back up its data (safely, while it runs) - not its encryption key
#   pocketid_ctl.sh restore <file>   - replace its data with a backup's (made with the same encryption key), backing up
#                                      what's there first
#   pocketid_ctl.sh daily            - the daily job: a backup, and keeping the log small
#   pocketid_ctl.sh nginx            - rewrite the Nginx app's sites (its own comes from its nginx.json), and reload it

APP_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "${APP_PATH}")"
DATA_PATH="${APPS_PATH}/_pocket-id"
# Its databases and uploads, and what it can download again: its user's
STATE_PATH="${DATA_PATH}/data"
CACHE_PATH="${DATA_PATH}/cache"
# Its temporary files: it can't use /var/tmp, as the NAS keeps /var closed to other users than root
TMP_PATH="${DATA_PATH}/tmp"
BIN="${APP_PATH}/binaries"
SETTINGS_FILE="${DATA_PATH}/settings"
ENV_FILE="${DATA_PATH}/pocket-id.env"
KEY_FILE="${DATA_PATH}/encryption_key"
# Made once its admin account exists
CLAIMED_FILE="${DATA_PATH}/admin_made"
APP_LOG="${DATA_PATH}/pocket-id.log"
PID_FILE=/var/run/pocket-id.pid
PORT=1411
# Where it runs while its admin account is made: nothing passes visitors on to it there
CLAIM_PORT=1412
# Its own user and group (created if missing): the IDs used when creating them
POCKETID_ID=495
LOG=/tmp/debug_apkg
# The NAS's php, wherever it's called from - e.g. the page, with a short PATH
PATH="${PATH}:/usr/bin:/bin:/usr/local/bin"

# Writes a line to the NAS's app log (/tmp/debug_apkg), with the time and the script's name, and prints it.
#
# $* The line
#
# Prints the line
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') pocket-id/pocketid_ctl.sh $*" >> ${LOG}
    echo "$*"
}

# A setting from the app's settings file (KEY=value lines, written by its management page).
#
# $1 name    The setting (e.g. BACKUP_KEEP)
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
# Prints them (e.g. 495 495), or nothing if there's no such user
pocketid_ids() {
    awk -F: '$1 == "pocketid" { print $3 " " $4 }' /etc/passwd
}

# Creates its user (the NAS's user list is in RAM, so this is redone at every boot), its folders, its default settings
# and its encryption key.
#
# Returns 0 once done
setup() {
    grep -q '^pocketid:' /etc/group || addgroup -g ${POCKETID_ID} pocketid
    grep -q '^pocketid:' /etc/passwd \
        || adduser -D -H -h /nonexistent -s /bin/false -u ${POCKETID_ID} -G pocketid pocketid

    if [ -z "$(pocketid_ids)" ]; then
        log "Could not create the pocketid user (are ID ${POCKETID_ID}'s user or group already taken?)"

        return 1
    fi

    set -- $(pocketid_ids)

    # The settings, encryption key, backups and log: root's. Its databases, uploads and cache: its user's
    mkdir -p "${STATE_PATH}" "${CACHE_PATH}" "${TMP_PATH}"
    chown root:root "${DATA_PATH}"
    chmod 711 "${DATA_PATH}"
    chown -R "$1:$2" "${STATE_PATH}" "${CACHE_PATH}" "${TMP_PATH}"
    chmod 700 "${STATE_PATH}" "${CACHE_PATH}" "${TMP_PATH}"

    if [ ! -f "${SETTINGS_FILE}" ]; then
        log "creating the default settings: ${SETTINGS_FILE}"
        printf 'BACKUP_DIR=\nBACKUP_KEEP=14\n' > "${SETTINGS_FILE}"
    fi

    chmod 600 "${SETTINGS_FILE}"

    if [ ! -s "${KEY_FILE}" ]; then
        # A new key can't read data that was written with another one: never make one for data that's already there
        if [ -f "${STATE_PATH}/pocket-id.db" ]; then
            log "Its encryption key is missing: put your copy of it back in ${KEY_FILE}"

            return 1
        fi

        ( umask 077 && tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 44 > "${KEY_FILE}" )
        log 'made its encryption key'
    fi

    chmod 600 "${KEY_FILE}"
    touch "${APP_LOG}"
    chmod 600 "${APP_LOG}"
}

# Writes its environment. Its address (APP_URL) is its site's in the Nginx app, which its passkeys belong to: while
# there's no such site (e.g. the Nginx app is being reinstalled) the last one is kept.
#
# Returns 0 once written
write_env() {
    # (only an address: PHP may print warnings too, e.g. about a damaged settings file of the Nginx app)
    url="$(php "${APP_PATH}/lib/pocketid.php" url "${APPS_PATH}" 2>/dev/null \
        | grep -E '^https://[A-Za-z0-9.-]+(:[0-9]+)?$' | tail -n 1)"
    [ -n "${url}" ] || url="$(sed -n "s/^APP_URL='\(.*\)'$/\1/p" "${ENV_FILE}" 2>/dev/null)"
    ( umask 077 && cat > "${ENV_FILE}" <<END
APP_URL='${url:-http://localhost:${PORT}}'
HOST='127.0.0.1'
PORT='${PORT}'
TRUST_PROXY='127.0.0.1'
DB_CONNECTION_STRING='${STATE_PATH}'
UPLOAD_PATH='${STATE_PATH}/uploads'
CACHE_PATH='${CACHE_PATH}'
TMPDIR='${TMP_PATH}'
LOG_LEVEL='warn'
VERSION_CHECK_DISABLED='true'
ANALYTICS_DISABLED='true'
SSL_CERT_FILE='${BIN}/ca-certificates.crt'
END
    )
}

# Runs the program as its user, with its environment and encryption key, in place of the (sub)shell calling it.
#
# $@ Its arguments (none: the server)
run_pocketid() {
    cd "${STATE_PATH}" || exit 1
    set -a
    . "${ENV_FILE}"
    ENCRYPTION_KEY="$(cat "${KEY_FILE}")"
    [ -z "${RUN_PORT}" ] || PORT="${RUN_PORT}"
    [ -z "${RUN_NO_EMAIL}" ] || REQUIRE_USER_EMAIL=false
    set +a
    umask 077
    exec "${BIN}/pocketid_runas" $(pocketid_ids) "${BIN}/pocket-id" "$@"
}

# Starts the server in the background (its output in its log) and waits (up to 60 seconds) for it to answer, while
# it's still running - not something else on the port.
#
# $1 port     The port
# $2 no_email 1 to let an account be made without an email address
#
# Returns 0 once it answers
launch() {
    ( RUN_PORT="$1"; RUN_NO_EMAIL="$2"; run_pocketid ) >> "${APP_LOG}" 2>&1 &
    echo $! > "${PID_FILE}"
    waited=0

    while [ ${waited} -lt 60 ]; do
        running || break
        [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/healthz" 2>/dev/null)" = 204 ] && return 0
        sleep 1
        waited=$((waited + 1))
    done

    log "Pocket ID did not start (see ${APP_LOG}): $(tail -n 2 "${APP_LOG}" 2>/dev/null | tr '\n' ' ')"
    stop > /dev/null

    return 1
}

# The first time: its admin account (admin). Until there's an account, Pocket ID lets whoever opens it first make
# themselves its admin - so it's made here, on a port that no visitor can reach. It has no passkey yet: the page gives
# a link that signs in to it.
#
# Returns 0 once there's an admin account
claim() {
    [ -f "${CLAIMED_FILE}" ] && return 0

    launch "${CLAIM_PORT}" 1 || return 1
    status="$(curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        -d '{"username":"admin","firstName":"Admin"}' "http://127.0.0.1:${CLAIM_PORT}/api/signup/setup")"
    stop > /dev/null

    # 409: there are accounts already (e.g. data copied from another Pocket ID)
    case "${status}" in
        200 | 201) log "made Pocket ID's admin account (admin)" ;;
        409) log 'Pocket ID already has accounts' ;;
        *)
            log "Could not make Pocket ID's admin account (HTTP ${status}, see ${APP_LOG})"

            return 1
            ;;
    esac

    touch "${CLAIMED_FILE}"
}

# Starts it as its own user, making its admin account the first time.
#
# Returns 0 once it answers
start() {
    if running; then
        log "Pocket ID is already running with PID: $(cat ${PID_FILE})"

        return 0
    fi

    setup || return 1
    write_env || return 1
    claim || return 1
    log "starting Pocket ID on 127.0.0.1:${PORT} (log: ${APP_LOG})"
    launch "${PORT}" '' || return 1
    log "Pocket ID started with PID: $(cat ${PID_FILE})"
}

# Stops it: politely first, then (after 20 seconds) by force.
#
# Returns 0 once stopped
stop() {
    if running; then
        pid="$(cat "${PID_FILE}")"
        log "stopping Pocket ID (PID ${pid})"
        kill "${pid}"
        waited=0

        while kill -0 "${pid}" 2>/dev/null; do
            if [ ${waited} -ge 20 ]; then
                log 'Pocket ID did not stop within 20 seconds, killing it'
                kill -9 "${pid}" 2>/dev/null
                break
            fi

            sleep 1
            waited=$((waited + 1))
        done
    fi

    rm -f "${PID_FILE}"
}

# A link that signs a user in once, without a passkey: how the admin account is first used, and the way back in for
# someone who has lost theirs.
#
# $1 user Their user name or email address
#
# Prints the link, or what went wrong; returns 0 if there's a link
link() {
    if ! running; then
        echo "Pocket ID isn't running"

        return 1
    fi

    output="$( ( run_pocketid one-time-access-token -- "$1" ) 2>&1 )"
    url="$(echo "${output}" | sed -n 's/^Use the following URL to sign in once: //p')"

    if [ -z "${url}" ]; then
        echo "${output}" | sed -n 's/^Error: //p'

        return 1
    fi

    echo "${url}"
}

# Backs up its data (databases, settings and uploads) to a ZIP file with Pocket ID's own export - a consistent copy,
# even while it runs - and keeps only the newest ones.
#
# Prints the backup's name, or what went wrong; returns 0 once backed up
backup() {
    dir="$(setting BACKUP_DIR "${DATA_PATH}/backups")"
    keep="$(setting BACKUP_KEEP 14)"

    if [ ! -f "${STATE_PATH}/pocket-id.db" ] || [ ! -f "${ENV_FILE}" ]; then
        log 'Nothing to back up yet: Pocket ID has not been started'

        return 1
    fi

    if [ ! -d "${dir}" ]; then
        if ! mkdir -p "${dir}" || ! chmod 700 "${dir}"; then
            log "Could not create the backup folder: ${dir}"

            return 1
        fi
    fi

    file="${dir}/pocket-id-$(date '+%Y%m%d-%H%M%S').zip"

    if ! ( umask 077 && : > "${file}.tmp" && run_pocketid export --path - > "${file}.tmp" 2>> "${APP_LOG}" ) \
        || [ "$(head -c 2 "${file}.tmp")" != PK ] || ! mv -f "${file}.tmp" "${file}"; then
        log "The backup failed (see ${APP_LOG})"
        rm -f "${file}.tmp"

        return 1
    fi

    log "backed up to: ${file}"

    ls -1 "${dir}"/pocket-id-*.zip 2>/dev/null | sort -r | awk -v keep="${keep}" 'NR > keep' | while read -r old; do
        rm -f "${old}"
    done
}

# Replaces its data with a backup's (from this app, or pocket-id export elsewhere), after backing up what's there.
#
# $1 file The backup
#
# Returns 0 once it's running with the backup's data
restore() {
    if [ ! -f "$1" ] || [ "$(head -c 2 "$1")" != PK ]; then
        log "Not a backup of Pocket ID: $1"

        return 1
    fi

    # A copy, as backing up may remove the oldest backups
    setup && write_env || return 1
    copy="${DATA_PATH}/restoring.zip"
    ( umask 077 && cp "$1" "${copy}" ) || return 1

    if [ -f "${STATE_PATH}/pocket-id.db" ] && ! backup; then
        rm -f "${copy}"
        log 'Nothing was restored: what is there now could not be backed up first'

        return 1
    fi

    stop

    if ! ( run_pocketid import --yes --path - ) < "${copy}" >> "${APP_LOG}" 2>&1; then
        rm -f "${copy}"
        log "The backup could not be restored (see ${APP_LOG})"
        start

        return 1
    fi

    rm -f "${copy}"
    touch "${CLAIMED_FILE}"
    log "restored: $1"

    if ! start; then
        log "Is ${KEY_FILE} the encryption key the backup was made with?"

        return 1
    fi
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

# Keeps its log under 1MB (the previous part is kept as pocket-id.log.1).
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
    link) link "$2" ;;
    backup) backup ;;
    restore) restore "$2" ;;
    daily)
        backup
        rotate_log
        ;;
    nginx) nginx_site ;;
    *)
        echo "Usage: $0 setup|start|stop|restart|link <user>|backup|restore <file>|daily|nginx" >&2

        exit 1
        ;;
esac
