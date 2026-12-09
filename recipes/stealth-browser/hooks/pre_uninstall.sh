#!/bin/sh
# Before the recipe is removed (the Store's pre_uninstall hook): the apps that use this browser stop using it (if they
# do) - which restarts them: changedetection.io, so that its watches fall back to plain requests rather than failing,
# and μTube, which goes back to its built-in PO token minter. Run in the recipe's folder (in Nas_Prog, next to the
# apps').

APPS_PATH="$(dirname "${STORE_DATA:-$(pwd)}")"

# Has one app stop using the browser (restarting it), if it uses it.
#
# $1 app     The app's folder (in Nas_Prog)
# $2 setting The line in its settings file that says it uses the browser
# $3 command Its control script's command that makes it stop
# $4 name    Its name, for the messages
#
# Prints what happened
stop_using() {
    local ctl="${APPS_PATH}/$1/$1_ctl.sh"

    [ -f "${ctl}" ] || return 0
    grep -qx "$2" "${APPS_PATH}/_$1/settings" 2>/dev/null || return 0

    sh "${ctl}" $3 > /dev/null 2>&1 \
        && echo "$4 no longer uses this browser (restarted)" \
        || echo "$4 could not be restarted without the browser - see its page"
}

stop_using changedetection 'BROWSER_URL=stealth' 'browser off' changedetection.io
stop_using utube 'POTOKEN=stealth' 'potoken off' 'μTube'

exit 0
