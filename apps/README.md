# Apps

This `apps` directory houses the build files for all WD NAS devices in their own directories.

They are all packaged from an editable `build.sh` bash file, which has a few helpers to parse the `apkg.rc` file and load some useful variables and functions into it *(see [Build Helpers](#build-helpers) below)*.

They must contain all the shell files as described in the [guide](../guides/README.md#package-contents), but to make creating these files easier, they all load in an identical set of pre-defined variables and functions *(see [Script Helpers](#script-helpers) below)*.

## Building an app

From the project root directory:

```bash
./build.sh <app_name>
```

The WD bin files will be created in `packages/<app_name>/`.

If you don't have docker installed, see the [guide](../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../docker/WINDOWS.md) for WSL / docker installation.

## Build Helpers

The `build_helpers.sh` defines some useful variables and functions, but also ensures that files are moved to the correct locations before and after build.

In addition to these, build scripts also load in all [APKG helpers](#apkg-helpers).

### Variables

| Variable         | Description                                      |
| ---------------- | ------------------------------------------------ |
| `${APP_PATH}`    | The absolute path of the app                     |
| `${APP_NAME}`    | The directory name *(name)* of the app           |
| `${APP_VERSION}` | The version of the app                           |
| `${APPS_PATH}`   | The absolute path of the parent `apps` directory |
| `${REPO_PATH}`   | The absolute path of the whole project directory |
| `${RELEASE_DIR}` | The directory where this app will be built       |

### Functions

`build()` - handles building the package. It accepts a list of [model names](../guides/README.md#packaging-command) and a final variable of the architecture *(either `amd64` or `armhf`) for those specific models.

```bash
build "MyCloudPR4100" "MyCloudPR2100" "WDMyCloudDL4100" "WDMyCloudDL2100" "amd64"
```

`models_wanted()` - succeeds if any of the given models will be built. Build loops use it to skip downloads for architectures that `MODEL_OVERRIDE` excludes.

```bash
models_wanted ${MODELS[${ARCH}]} || continue
```

`download()` - downloads a file once into `packages/cache/` and copies it into the current directory *(later builds reuse the cached copy)*. Give it a file name that includes the version, as the cache is keyed by name.

```bash
download "https://example.com/app-1.2.3.tar.gz" "app-1.2.3.tar.gz" || abort "download failed"
```

`abort()` - stops execution and restores any temporarily moved files with an error message.

```bash
abort "$(pwd)/filename could not be found"
```

## Script Helpers

WD NAS device scripts are called from two locations and with three combinations of input parameters! This script normalises this and provides a consistent set of variables / functions for each.

In addition to these, all scripts also load in all [APKG helpers](#apkg-helpers).

### Variables

| Variable                      | Description                                                      | Example                            |
| ----------------------------- | ---------------------------------------------------------------- | ---------------------------------- |
| `${LOG}`                      | The location of the install / run log                            | `/tmp/debug_apkg`                  |
| `${APP_SCRIPT}`               | The name of the shell script currently running                   | `install.sh`                       |
| `${APP_NAME}`                 | The name of the app                                              | `template`                         |
| `${APP_PATH}`                 | The absolute path to where the app is *(or will be)* installed   | `/mnt/HD/HD_a2/Nas_Prog/template`  |
| `${APP_VERSION}`              | The version of the app                                           | `0.0.1`                            |
| `${APP_WEB_PATH}`             | The location of the web path that this app will use              | `/var/www/template`                |
| `${APP_MANAGE_PATH}`          | Where management pages go: only here does the NAS require a login *(see [Management pages](#management-pages))* | `/var/www/apps/template` |
| `${APP_PORT}`                 | The port that this app will listen on                            | `1234`                             |
| `${APP_UPLOAD_PATH}`          | The path where the app will be initially uploaded                | `/mnt/HD/HD_a2/Nas_Prog/_install`  |
| `${APPS_PATH}`                | The path where all apps will be installed                        | `/mnt/HD/HD_a2/Nas_Prog`           |
| `${APP_PERSISTENT_DATA_PATH}` | The path where any persistent data for this app should be stored | `/mnt/HD/HD_a2/Nas_Prog/_template` |
| `${USER_GROUP}`               | The system group that the app should run under                   | `mygroup`                          |
| `${USER_NAME}`                | The system user that the app should run as                       | `myuser`                           |
| `${LDC_PATH}`                 | The LD config file path                                          | `/etc/ld.so.conf`                  |
| `${PROFILE_PATH}`             | The shell profile path                                           | `/etc/profile`                     |
| `${HARDWARE_MODEL}`           | The WD NAS device [model](../guides/README.md#packaging-command) | `MyCloudPR4100`                    |
| `${HARDWARE_KERNEL_ARCH}`     | The WD NAS device kernel architecture *(x86_64 or armv7l)*       | `x86_64`                           |
| `${HARDWARE_DEBIAN_ARCH}`     | The WD NAS device Debian architecture *(amd64 or armhf)*         | `amd64`                            |
| `${HARDWARE_TOOLCHAIN}`       | The toolchain needed to build for the architecture               | `x86_64-linux-gnu`                 |
| `${DATA_VOL_1}`               | The first data volume *(if present)*                             | `/mnt/HD/HD_a2`                    |
| `${DATA_VOL_2}`               | The second data volume *(if present)*                            | `/mnt/HD/HD_b2`                    |
| `${DATA_VOL_3}`               | The third data volume *(if present)*                             | `/mnt/HD/HD_c2`                    |
| `${DATA_VOL_4}`               | The fourth data volume *(if present)*                            | `/mnt/HD/HD_d2`                    |

### Functions

`log` - a simple function to write to a log file

```bash
log "Log contents"
```

`is_running` - succeeds if the process in a PID file is running *(e.g. to avoid starting a second copy)*

```bash
if is_running "/var/run/${APP_NAME}.pid"; then
	log "already running"
	exit 0
fi
```

`stop_process` - stops the process in a PID file, waiting up to a number of seconds *(default 10)* for it to exit before killing it, then removes the PID file

```bash
stop_process "/var/run/${APP_NAME}.pid" 30
```

`cron_add` - adds one of the app's cron jobs *(or changes its schedule or command)*: to root's crontab, so it runs from now on, and to WD's own list of cron jobs *(`xmldbc`, `/system_mgr/crond`)*. **The firmware writes root's crontab afresh from that list every night at midnight** *(and at boot)*: a line only added to the crontab is gone the next morning. The list isn't saved to flash, so call it in `init.sh` *(which runs at every boot)*. Its tag is `<app>-<job>`.

`cron_remove` - removes jobs added by `cron_add`, by their tags, from both - in `clean.sh`

```bash
cron_add '5 3 * * *' "${APP_PATH}/myapp_ctl.sh daily" "${APP_NAME}-daily"    # init.sh
cron_remove "${APP_NAME}-daily"                                             # clean.sh
```

For scripts of your own on a schedule *(or at boot)*, there's the [Tasks app](tasks/README.md).

If `AddonDefaultGroup` / `AddonDefaultUser` are set in `apkg.rc`, `init.sh` also creates that group and a locked user *(no password, no login shell)* when they don't already exist. Existing users and groups are never removed or changed.

## Management pages

An app can have a management page in the NAS dashboard *(e.g. ValKey's, to show and change its password)*. This needs care, because app pages run PHP **as root**, and pages under `/var/www/<app>/` can be opened **without logging in** to the NAS. The one place the NAS itself requires a login is `/var/www/apps/<app>/` *(`${APP_MANAGE_PATH}`)*: `nasAdmin` only passes requests there with a valid login token *(its signature, expiry, client IP and origin are checked)*.

To add one:

- Put the page and its API in the app's `manage/` folder *(e.g. `manage/index.php` and `manage/api.php`)*. The build adds `manage_helpers.php` to it.
- Set `CenterType: 1` and `AddonIndexPage: index.php` in `apkg.rc`, so the dashboard shows the page.
- In `init.sh`, link `manage/*` *(and `web/*`, for the icon)* into `${APP_MANAGE_PATH}` - never into `${APP_WEB_PATH}`. Remove `${APP_MANAGE_PATH}` in `clean.sh`.
- Start every PHP file with `require __DIR__ . '/manage_helpers.php';` and `manage_require_admin('<app>');`, which only allows NAS admins *(the `administrators` group, from WD's own server-side session)* and only under `/apps/<app>/`.
- Start every action that changes or reveals something with `manage_require_action('<app>');`, which requires a POST with the page's CSRF token *(from `manage_csrf_token('<app>')`)*.
- Run commands with `manage_run()` *(no shell, secrets via stdin or the environment)* and write files with `manage_write_file()`. Fetch pages from the app's own web server with `manage_http_get()`: WD's PHP has `allow_url_fopen` turned off, so `file_get_contents()` can't fetch URLs.
- The dashboard injects the page into its own window, so scope all CSS to the page's own element, wrap the script in a closure *(a global `$` breaks the dashboard's jQuery)*, and send `X-Requested-With: XMLHttpRequest` with every request *(`nasAdmin` refuses requests without it)*.

Never trust the `login_username` cookie: browsers can set it to anything.

## User and group IDs

Apps that don't run as root create a user and a group of their own on the NAS *(in its `*_ctl.sh` `setup`, with BusyBox's `adduser` / `addgroup` - both with the same ID)*. The NAS's user list is in RAM, so they're created again at every boot - always with the same ID, as their files on the volumes keep it. Two apps with the same ID would clash: whichever starts second can't create its user, and doesn't start.

So each app has its own ID, listed here. They count down from 99 *(below 51 are the systems' own IDs)*, then - that range being full - from 499 to 400 *(clear of the NAS's own: `admin` 500, `nobody` 501, its users and their groups from 1000, WD's services' groups counting down from 999 - `restsdk` is 990)*. For a new app, take the one `python3 ci/ids.py next` prints and add it here. CI's `plan` job runs `python3 ci/ids.py check`, which fails if two apps share an ID, an app takes a reserved one, or this list no longer matches the apps' scripts *(`python3 ci/ids.py list` shows what they use)*.

| ID | App | Its user and group |
|---|---|---|
| 99 | [`wikijs`](wikijs/README.md) | `wikijs` |
| 98 | [`bookstack`](bookstack/README.md) | `bookstack` |
| 97 | [`transmission`](transmission/README.md) | `transmission` |
| 96 | [`paperless-ngx`](paperless-ngx/README.md) | `paperless` |
| 95 | The NAS itself: WD's `ftp` user | - |
| 94 | [`headlamp`](headlamp/README.md) | `headlamp` |
| 93 | [`tautulli`](tautulli/README.md) | `tautulli` |
| 92 | [`bugsink`](bugsink/README.md) | `bugsink` |
| 91 | [`redis_exporter`](redis_exporter/README.md) | `redis_exporter` |
| 90 | [`mysqld_exporter`](mysqld_exporter/README.md) | `mysqld_exporter` |
| 89 | [`postgres_exporter`](postgres_exporter/README.md) | `postgres_exporter` |
| 88 | [`adminer`](adminer/README.md) | `adminer` |
| 87 | [`kvweb`](kvweb/README.md) | `kvweb` |
| 86 | [`pgweb`](pgweb/README.md) | `pgweb` |
| 85 | [`openssh`](openssh/README.md) | `sshpriv` |
| 84 | [`qbittorrent`](qbittorrent/README.md) | `qbittorrent` |
| 83 | [`audiobookshelf`](audiobookshelf/README.md) | `audiobookshelf` |
| 82 | [`icecast`](icecast/README.md) | `icecast` |
| 81 | [`copyparty`](copyparty/README.md) | `copyparty` |
| 80 | [`calibre-web`](calibre-web/README.md) | `calibreweb` |
| 79 | [`music-assistant`](music-assistant/README.md) | `musicassistant` |
| 78 | [`navidrome`](navidrome/README.md) | `navidrome` |
| 77 | [`forgejo`](forgejo/README.md) | `forgejo` |
| 76 | [`ntfy`](ntfy/README.md) | `ntfy` |
| 75 | [`loki`](loki/README.md) | `loki` |
| 74 | [`grafana`](grafana/README.md) | `grafana` |
| 73 | [`prometheus`](prometheus/README.md) | `prometheus` |
| 72 | [`uptime-kuma`](uptime-kuma/README.md) | `uptimekuma` |
| 71 | [`vaultwarden`](vaultwarden/README.md) | `vaultwarden` |
| 70 | [`postgresql`](postgresql/README.md) | `postgres` |
| 69 | [`phpbb`](phpbb/README.md) | `phpbb` |
| 68 | [`rclone`](rclone/README.md) | `rclone` |
| 67 | [`mongodb`](mongodb/README.md) | `mongodb` |
| 66 | [`compass-web`](compass-web/README.md) | `compassweb` |
| 65 | [`scrutiny`](scrutiny/README.md) | `scrutiny` |
| 64 | [`nextcloud`](nextcloud/README.md) | `nextcloud` |
| 63 | [`miniflux`](miniflux/README.md) | `miniflux` |
| 62 | [`template`](template/README.md) | `template` |
| 61 | [`memos`](memos/README.md) | `memos` |
| 60 | Debian's and Ubuntu's `games` group, in the test suites' stand-ins for the NAS | - |
| 59 | [`vikunja`](vikunja/README.md) | `vikunja` |
| 58 | [`homebox`](homebox/README.md) | `homebox` |
| 57 | [`adguardhome`](adguardhome/README.md) | `adguardhome` |
| 56 | [`linkding`](linkding/README.md) | `linkding` |
| 55 | [`firefly-iii`](firefly-iii/README.md) | `firefly` |
| 54 | [`retroassembly`](retroassembly/README.md) | `retroassembly` |
| 53 | [`radicale`](radicale/README.md) | `radicale` |
| 52 | [`metube`](metube/README.md) | `metube` *(in the share group)* |
| 51 | [`changedetection`](changedetection/README.md) | `changedetection` |
| 499 | [`tubehaus`](tubehaus/README.md) | `tubehaus` |
| 498 | [`utube`](utube/README.md) | `utube` |
| 497 | [`filebrowser`](filebrowser/README.md) | `filebrowser` |
| 496 | [`buggregator`](buggregator/README.md) | `buggregator` |
| 495 | [`pocket-id`](pocket-id/README.md) | `pocketid` |

## APKG Helpers

The helpers for the `apkg.rc` file may be used **both** in the local build script and on the WD NAS devices, so it has been separated into its own file.

### Variables

| Variable                      | Description                                                  |
| ----------------------------- | ------------------------------------------------------------ |
| `${APKG_PACKAGE}`             | The app name                                                 |
| `${APKG_VERSION}`             | The app version                                              |
| `${APKG_PACKAGER}`            | The packager's name                                          |
| `${APKG_EMAIL}`               | The creator / packager's email *(for support)*               |
| `${APKG_HOMEPAGE}`            | The app's homepage                                           |
| `${APKG_DESCRIPTION}`         | A brief app description                                      |
| `${APKG_ICON}`                | A logo to show in the web UI                                 |
| `${APKG_ADDON_SHOW_NAME}`     | The Web UI app name                                          |
| `${APKG_ADDON_INDEX_PAGE}`    | The web UI configure source                                  |
| `${APKG_ADDON_USED_PORT}`     | The port used by the app                                     |
| `${APKG_ADDON_DEFAULT_PORT}`  |                                                              |
| `${APKG_ADDON_DEFAULT_GROUP}` | The system group that the app should run under               |
| `${APKG_ADDON_DEFAULT_USER}`  | The system user that the app should run as                   |
| `${APKG_INST_DEPEND}`         | Any other apps that this app depends upon for installation   |
| `${APKG_INST_CONFLICT}`       | Any other apps that this app conflicts with at installation  |
| `${APKG_START_DEPEND}`        | Any other apps that this app depends upon at startup         |
| `${APKG_START_CONFLICT}`      | Any other apps that this app conflicts with at startup       |
| `${APKG_CENTER_TYPE}`         | Embed app configuration UI: 0 - own page, 1 - web UI page    |
| `${APKG_USER_CONTROL}`        | Controllable by: 0 - any user, 1 - admin only                |
| `${APKG_MIN_FW_VER}`          | The minimum compatible firmware version                      |
| `${APKG_MAX_FW_VER}`          | The maximum compatible firmware version                      |
| `${APKG_INDIVIDUAL_FLAG}`     | The web UI will show some notice information for apps        |
| `${APKG_HIDDEN}`              | Should the app appear for users                              |

***N.B.** these variables may well be blank (depending upon the app).*

### Functions

`check_apkg_variables` - accepts no arguments, but checks that all `apkg.rc` variables are valid.

```bash
check_apkg_variables
```
