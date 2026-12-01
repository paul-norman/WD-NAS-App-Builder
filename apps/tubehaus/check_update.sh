#!/bin/sh
# Weekly (from root's crontab, see init.sh): checks for a new release of TubeHaus's server (its tags v<version>, on
# GitHub - not its apps', app-v<version>) and shows it as a NAS alert (once per release). Can also be run by hand

APP_PATH="$(dirname "$(readlink -f "$0")")"
LAST_FILE="$(dirname "${APP_PATH}")/_tubehaus/last_update_alert"
API='https://api.github.com/repos/biolend83/tubehaus/releases?per_page=30'

# Without the app's own packaging revision, e.g. 2.10.7-1
INSTALLED="$(sed -n 's/^Version:[[:space:]]*//p' "${APP_PATH}/apkg.rc" | tr -d '\r' | sed 's/-[0-9]*$//')"

if command -v curl > /dev/null; then
    RESPONSE="$(curl -sf --max-time 20 "${API}")"
else
    RESPONSE="$(wget -qO- "${API}")"
fi

# (newest first: the first server release's)
LATEST="$(echo "${RESPONSE}" | sed -n 's/.*"tag_name":[[:space:]]*"v\([0-9][^"]*\)".*/\1/p' | head -n 1)"
[ -n "${LATEST}" ] || exit 0

if [ "${LATEST}" != "${INSTALLED}" ] && [ "${LATEST}" != "$(cat "${LAST_FILE}" 2>/dev/null)" ] \
    && [ -x /usr/sbin/alert_test ]; then
    /usr/sbin/alert_test -a 1501 -p "<br><br><b>TubeHaus ${LATEST}</b> (installed: ${INSTALLED})" -f
    echo "${LATEST}" > "${LAST_FILE}"
    echo "Alert shown: TubeHaus ${LATEST} is available (installed: ${INSTALLED})"
else
    echo "No alert: installed ${INSTALLED}, latest ${LATEST}"
fi
