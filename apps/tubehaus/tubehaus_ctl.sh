#!/bin/sh
# Runs TubeHaus (a private YouTube client) as its own user: its server and its web app in one process (the app's front,
# front.py), with its SABR helper (Deno) as a child. The Nginx app serves it at https://tubehaus.<its domain> - by default
# (LISTEN=local, when the Nginx app is installed) only that way: it then listens on the NAS itself only (127.0.0.1).
# With LISTEN=all it's also at http://<nas-ip>:3011 on the local network. YouTube is asked directly (no Cloudflare WARP:
# a home connection needs no detour). Its data is in the persistent path (Nas_Prog/_tubehaus - kept across reinstalls):
# its accounts, libraries and settings in state/ (TubeHaus's own: the settings page in TubeHaus), saved videos in
# state/dl.
#   tubehaus_ctl.sh setup   - create its user, folders and settings (where missing)
#   tubehaus_ctl.sh start   - start it (on port 3011), checking that it's answering
#   tubehaus_ctl.sh stop    - stop it (and its helpers)
#   tubehaus_ctl.sh restart - stop, then start
#   tubehaus_ctl.sh doctor  - run TubeHaus's own checks (YouTube reachable, Deno, yt-dlp...), printing them
#   tubehaus_ctl.sh nginx   - rewrite the Nginx app's sites (its own comes from its nginx.json), and reload it
#   tubehaus_ctl.sh daily   - keep its log small

APP_PATH="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "${APP_PATH}")"
DATA_PATH="${APPS_PATH}/_tubehaus"
BIN="${APP_PATH}/binaries"
STATE_PATH="${DATA_PATH}/state"
SETTINGS_FILE="${DATA_PATH}/settings"
APP_LOG="${DATA_PATH}/tubehaus.log"
PID_FILE=/var/run/tubehaus.pid
PORT=3011
# Its SABR helper (Deno), on the NAS itself only
SABR_PORT=3033
# Its own user and group (created if missing): the IDs used when creating them
TUBEHAUS_ID=499
LOG=/tmp/debug_apkg

# Writes a line to the NAS's app log (/tmp/debug_apkg), with the time and the script's name, and prints it.
#
# $* The line
#
# Prints the line
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') tubehaus/tubehaus_ctl.sh $*" >> ${LOG}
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
# Prints them (e.g. 499 499), or nothing if there's no such user
tubehaus_ids() {
    awk -F: '$1 == "tubehaus" { print $3 " " $4 }' /etc/passwd
}

# Creates its user (the NAS's user list is in RAM, so this is redone at every boot), its folders and its settings.
#
# Returns 0 once done
setup() {
    grep -q '^tubehaus:' /etc/group || addgroup -g ${TUBEHAUS_ID} tubehaus
    grep -q '^tubehaus:' /etc/passwd \
        || adduser -D -H -h "${STATE_PATH}" -s /bin/false -u ${TUBEHAUS_ID} -G tubehaus tubehaus

    if [ -z "$(tubehaus_ids)" ]; then
        log "Could not create the tubehaus user (are ID ${TUBEHAUS_ID}'s user or group already taken?)"

        return 1
    fi

    # Its folder and settings: root's. TubeHaus's own data (state/): its user's only
    mkdir -p "${STATE_PATH}"
    chown root:root "${DATA_PATH}"
    chmod 755 "${DATA_PATH}"
    chown -R tubehaus:tubehaus "${STATE_PATH}"
    chmod 700 "${STATE_PATH}"

    if [ ! -f "${SETTINGS_FILE}" ]; then
        # Only through the Nginx app - HTTPS - when it's installed
        listen=all
        [ -d "${APPS_PATH}/nginx" ] && listen=local
        log "creating the default settings: ${SETTINGS_FILE} (LISTEN=${listen})"
        printf 'LISTEN=%s\n' "${listen}" > "${SETTINGS_FILE}"
    fi

    chmod 600 "${SETTINGS_FILE}"
    touch "${APP_LOG}"
    chmod 600 "${APP_LOG}"
}

# The Nginx app's address for TubeHaus (its site's, whatever it was renamed to), if it has one.
#
# Prints it (e.g. https://tubehaus.example.com), or nothing
site_url() {
    local php

    [ -f "${APPS_PATH}/nginx/lib/sites.php" ] && [ -d "${APPS_PATH}/_nginx/sites" ] || return 0

    php="$(PATH="/usr/bin:/bin:/usr/local/bin:${PATH}" command -v php)"
    "${php:-php}" -r 'require $argv[1];
        $settings = sites_load($argv[2]);
        foreach ($settings["apps"] as $app) {
            if ($app["enabled"] && $settings["domain"] !== "" && rtrim($app["target"], "/") === $argv[3]) {
                echo "https://", sites_host($settings, $app);
                break;
            }
        }' "${APPS_PATH}/nginx/lib/sites.php" "${APPS_PATH}/_nginx" "http://127.0.0.1:${PORT}" 2>/dev/null
}

# The NAS's address on the local network.
#
# Prints it, or nothing
nas_ip() {
    ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1
}

# Exports TubeHaus's settings (its HT_* variables; the run-as helper passes its environment on): where it listens, its
# data, its programs, YouTube asked directly, and its address - the Nginx app's site, else the local network's (TubeHaus
# writes it into the links it gives its apps and players). Its Python trusts certifi's certificate authorities (bundled):
# it looks in /etc/ssl by default, where the NAS has none. No pre-loading (HT_VID_PREFETCH=0: the 4 videos recommended
# after each one opened, and each search's first 4): from one home address, the lookups they add get it rate-limited
# by YouTube ("This content isn't available, try again later") after a few dozen videos.
#
# Returns 0
export_settings() {
    local host url

    host=127.0.0.1
    [ "$(setting LISTEN local)" = all ] && host=0.0.0.0
    url="$(site_url)"

    if [ -z "${url}" ]; then
        url="http://$(nas_ip):${PORT}"
        [ "${host}" = 0.0.0.0 ] && [ -n "$(nas_ip)" ] || url="http://127.0.0.1:${PORT}"
    fi

    export HOME="${STATE_PATH}" PATH="${BIN}/bin:/usr/bin:/bin:/usr/sbin:/sbin" LANG=C.UTF-8
    export HT_BIND="${host}" HT_PORT="${PORT}" HT_STATE="${STATE_PATH}" HT_DOWNLOAD_DIR="${STATE_PATH}/dl"
    export HT_PUBLIC_URL="${url}" HT_YT_PROXY='' HT_WARP_ROTATE=0 HT_SABR_PORT="${SABR_PORT}"
    export HT_VID_PREFETCH=0
    export HT_YTDLP="${BIN}/bin/yt-dlp" HT_DENO="${BIN}/bin/deno" HT_JS="${BIN}/bin/deno"
    export DENO_DIR="${STATE_PATH}/deno" DENO_NO_UPDATE_CHECK=1 PYTHONDONTWRITEBYTECODE=1
    export SSL_CERT_FILE="${BIN}/python/lib/python3.14/site-packages/certifi/cacert.pem"
}

# Waits (up to 60 seconds) for it to answer, while it's still running - not something else on the port.
#
# Returns 0 once it answers
wait_up() {
    waited=0

    while [ ${waited} -lt 60 ]; do
        running || return 1
        curl -s -m 2 "http://127.0.0.1:${PORT}/api/p/health" 2>/dev/null | grep -q '"ok"' && return 0
        sleep 1
        waited=$((waited + 1))
    done

    return 1
}

# Starts it as its own user, in the background (its output in its log), on the NAS itself or on every address.
#
# Returns 0 once it answers
start() {
    if running; then
        log "TubeHaus is already running with PID: $(cat ${PID_FILE})"

        return 0
    fi

    setup || return 1

    set -- $(tubehaus_ids)
    export_settings
    log "starting TubeHaus on ${HT_BIND}:${PORT} (its address: ${HT_PUBLIC_URL})"
    cd "${STATE_PATH}" || return 1
    ( exec "${BIN}/tubehaus_runas" "$1" "$2" - "${BIN}/python/bin/python3" "${APP_PATH}/front.py" "${BIN}/tubehaus" ) \
        >> "${APP_LOG}" 2>&1 &
    echo $! > "${PID_FILE}"

    if ! wait_up; then
        log "TubeHaus did not start (see ${APP_LOG}): $(tail -n 2 "${APP_LOG}" 2>/dev/null | tr '\n' ' ')"

        return 1
    fi

    log "TubeHaus started with PID: $(cat ${PID_FILE})"
}

# The processes a process started (TubeHaus's: its SABR helper, yt-dlp, ffmpeg), and theirs.
#
# $1 pid The process
#
# Prints their PIDs, one a line
descendants() {
    local child

    for child in $(awk -v parent="$1" '$4 == parent { print $1 }' /proc/[0-9]*/stat 2>/dev/null); do
        echo "${child}"
        descendants "${child}"
    done
}

# Stops it: politely first, then (after 10 seconds) by force - and the helpers it started (its SABR helper would
# otherwise keep its port).
#
# Returns 0 once stopped
stop() {
    if running; then
        pid="$(cat "${PID_FILE}")"
        children="$(descendants "${pid}")"
        log "stopping TubeHaus (PID ${pid})"
        kill "${pid}" ${children} 2>/dev/null
        waited=0

        while kill -0 "${pid}" 2>/dev/null; do
            if [ ${waited} -ge 10 ]; then
                kill -9 "${pid}" 2>/dev/null
                break
            fi
            sleep 1
            waited=$((waited + 1))
        done

        # (any left, by force)
        kill -9 ${children} 2>/dev/null
    fi

    rm -f "${PID_FILE}"
}

# Runs TubeHaus's own checks (its settings, YouTube reachable, Deno, yt-dlp, ffmpeg...), as its user.
#
# Prints them; returns 0 if nothing required failed
doctor() {
    setup > /dev/null || return 1

    set -- $(tubehaus_ids)
    export_settings
    cd "${STATE_PATH}" || return 1
    "${BIN}/tubehaus_runas" "$1" "$2" - "${BIN}/python/bin/python3" "${APP_PATH}/front.py" "${BIN}/tubehaus" \
        --doctor 2>&1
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

# Keeps its log under 1MB (the previous part is kept as tubehaus.log.1).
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
    doctor) doctor ;;
    nginx) nginx_site ;;
    daily) rotate_log ;;
    *)
        echo "Usage: $0 setup|start|stop|restart|doctor|nginx|daily" >&2

        exit 1
        ;;
esac
