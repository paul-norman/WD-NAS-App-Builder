#!/bin/sh
# After an install, an update or a change of settings (the Store's post_install, post_update and post_change hooks, also
# run by setup.sh): waits for the API to answer (up to 3 minutes - Chrome starts with it), says where it is, then has the
# apps that use it (if they're installed) use it: changedetection.io (to load pages) and μTube (for SABR's PO tokens) -
# on an install; afterwards only those that already do (restarted, for a new port or token). Run in the recipe's folder
# (in Nas_Prog, next to the apps'), with .env's variables in the environment.

APPS_PATH="$(dirname "${STORE_DATA:-$(pwd)}")"
waited=0

# Has one app use the browser (restarting it): on an install, or if it already does.
#
# $1 app     The app's folder (in Nas_Prog)
# $2 setting The line in its settings file that says it uses the browser
# $3 command Its control script's command that makes it use the browser
# $4 name    Its name, for the messages
# $5 later   What to do on its page if it's installed later
#
# Prints what happened
use_browser() {
    local ctl="${APPS_PATH}/$1/$1_ctl.sh"

    if [ ! -f "${ctl}" ]; then
        echo "(The $4 app, if installed later: $5)"

        return 0
    fi

    # An install (or setup.sh): the app uses it; otherwise only if it already did
    if [ "${STORE_ACTION:-install}" != install ] && ! grep -qx "$2" "${APPS_PATH}/_$1/settings" 2>/dev/null; then
        return 0
    fi

    sh "${ctl}" $3 > /dev/null 2>&1 \
        && echo "$4 now uses this browser (restarted)" \
        || echo "$4 could not be restarted with this browser - see its page"
}

while [ "${waited}" -lt 180 ]; do
    curl -sf -m 3 "http://127.0.0.1:${PORT}/health" > /dev/null 2>&1 && break
    sleep 3
    waited=$((waited + 3))
done

if ! curl -sf -m 3 "http://127.0.0.1:${PORT}/health" > /dev/null 2>&1; then
    echo 'The browser is not answering yet (see: docker logs stealth-browser)'
elif [ "${HOST}" = '0.0.0.0' ]; then
    echo "The browser's API is answering on port ${PORT} - from the network too (with its token)"
else
    echo "The browser's API is answering at http://127.0.0.1:${PORT} (the NAS itself only)"
fi

use_browser changedetection 'BROWSER_URL=stealth' 'browser on' changedetection.io \
    'choose "The Stealth Browser on this NAS" on its page'
use_browser utube 'POTOKEN=stealth' 'potoken on' 'μTube' 'it uses this browser by itself'

exit 0
