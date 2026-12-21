#!/bin/sh

# Called upon app removal
    #    1. $INSTALL_PATH/stop.sh $INSTALL_PATH
    #    2. $INSTALL_PATH/clean.sh $INSTALL_PATH
    # -> 3. $INSTALL_PATH/remove.sh $INSTALL_PATH

# Called upon app reinstallation
    #    1. $INSTALL_PATH/stop.sh $INSTALL_PATH
    #    2. $INSTALL_PATH/clean.sh $INSTALL_PATH
    #    3. $INSTALL_PATH/preinst.sh $INSTALL_PATH
    # -> 4. $INSTALL_PATH/remove.sh $INSTALL_PATH
    #    5. $UPLOAD_PATH/install.sh $UPLOAD_PATH $INSTALL_PATH
    #    6. $INSTALL_PATH/init.sh $INSTALL_PATH
    #    7. $INSTALL_PATH/start.sh $INSTALL_PATH

# Load all the useful variables
. "$1/helpers.sh" "$0" "$1"

# ----------------------------------------------------------------------------
# Removes all the app completely.
#  - Audiobookshelf's database, covers, its own backups, settings and root password are kept in the persistent path
#    (Nas_Prog/_audiobookshelf); the copy of its web interface there is removed
# ----------------------------------------------------------------------------

log "Removing all files from: ${APP_PATH}"
rm -rf "${APP_PATH}"
# Its web interface's copy in the data folder is the app's own (copied again at the next start)
rm -rf "${APP_PERSISTENT_DATA_PATH}/client-react"

# Without the app's folder, the Nginx app no longer offers Audiobookshelf's site: rewrite its sites (back by itself on a
# reinstall)
if [ -f "${APPS_PATH}/nginx/lib/sites.php" ] && [ -d "${APPS_PATH}/_nginx/sites" ]; then
    php "${APPS_PATH}/nginx/lib/sites.php" generate "${APPS_PATH}/_nginx" && sh "${APPS_PATH}/nginx/nginx_ctl.sh" reload > /dev/null 2>&1
fi
