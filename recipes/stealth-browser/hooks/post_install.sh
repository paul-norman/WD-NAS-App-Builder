#!/bin/sh
# After an install, an update or a change of settings (the Store's post_install, post_update and post_change hooks, also
# run by setup.sh): waits for the API to answer (up to 3 minutes - Chrome starts with it), says where it is, then has the
# changedetection.io app (if it's installed) use it - on an install; afterwards only if it already does (restarted, for
# a new port or token). Run in the recipe's folder (in Nas_Prog, next to the app's), with .env's variables in the
# environment.

APPS_PATH="$(dirname "${STORE_DATA:-$(pwd)}")"
APP_CTL="${APPS_PATH}/changedetection/changedetection_ctl.sh"
APP_SETTINGS="${APPS_PATH}/_changedetection/settings"
waited=0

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

if [ ! -f "${APP_CTL}" ]; then
    echo '(The changedetection.io app, if installed later: choose "The Stealth Browser on this NAS" on its page)'

    exit 0
fi

# An install (or setup.sh): the app uses it; otherwise only if it already did
if [ "${STORE_ACTION:-install}" != install ] && ! grep -qx 'BROWSER_URL=stealth' "${APP_SETTINGS}" 2>/dev/null; then
    exit 0
fi

sh "${APP_CTL}" browser on > /dev/null 2>&1 \
    && echo 'changedetection.io now uses this browser (restarted)' \
    || echo 'changedetection.io could not be restarted with this browser - see its page'
