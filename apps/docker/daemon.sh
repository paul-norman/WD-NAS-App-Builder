#!/bin/sh

export DOCKER_RAMDISK=1

# The app's binaries (which dockerd looks for in the PATH) are linked into /sbin
export PATH="/sbin:/usr/sbin:/bin:/usr/bin:${PATH}"

LOG='/tmp/debug_apkg'

DOCKER=/sbin/docker
DOCKERD=/sbin/dockerd
DOCKER_PID_FILE=/var/run/docker.pid

# Persistent data lives next to the app (e.g. /mnt/HD/HD_a2/Nas_Prog/_docker), whichever volume it is installed on
APP_PATH="$(dirname "$(readlink -f "$0")")"
DOCKER_ROOT="$(dirname "${APP_PATH}")/_docker"
DOCKER_LOG="${DOCKER_ROOT}/docker.log"

DOCKER_CONFIG_FILE="${APP_PATH}/daemon.json"

# Kernel modules that WD's kernel lacks (overlay, iptable_raw), built from WD's GPL source by static/docker:
# modules/<model>/*.ko, with a "firmware" file listing the firmware versions they fit (one a line)
MODULES_PATH="${APP_PATH}/modules"

log() {
    if [ ! -f "${LOG}" ]; then
        touch ${LOG}
    fi

    if [ "$1" = '' ]; then
        echo '' >> ${LOG}
    elif [ "$1" = '---' ]; then
        echo '----------------------------------------------------------------' >> ${LOG}
    else
        echo "$(date '+%Y-%m-%d %H:%M:%S') docker/daemon.sh $1" >> ${LOG}
    fi
}

is_mountpoint() {
    awk -v mnt="$1" '$2 == mnt { found = 1 } END { exit !found }' /proc/self/mounts
}

# Whether the cgroup controllers are mounted the way runc expects (memory may be a link to a shared "cpu,memory" folder)
is_cgroup_setup() {
    [ -f /sys/fs/cgroup/memory/memory.limit_in_bytes ] && [ -f /sys/fs/cgroup/devices/devices.list ]
}

# Mounts the cgroup (v1) controllers as runc expects them: a tmpfs at /sys/fs/cgroup with a folder for each hierarchy.
# runc takes the folder above the first cgroup mount as the root of them all, so WD's own layout (on some models a
# single cpu,memory hierarchy mounted straight at /sys/fs/cgroup) gives it paths like /sys/fs/devices: that mount must
# go, not just be covered. Not WD's cgroupfs-mount: some firmware lacks it, and it mounts every controller on its own,
# which fails for controllers that still share a hierarchy (one that WD has made groups in outlives its mount)
mount_cgroups() {
    if is_cgroup_setup; then
        return 0
    fi

    if awk '$2 == "/sys/fs/cgroup" && $3 == "cgroup" { found = 1 } END { exit !found }' /proc/self/mounts; then
        log 'Unmounting the cgroup hierarchy at /sys/fs/cgroup (it is mounted again below, in its own folder)'

        if ! error="$(umount /sys/fs/cgroup 2>&1)"; then
            log "Could not unmount /sys/fs/cgroup: ${error}"

            return 1
        fi
    fi

    if ! is_mountpoint /sys/fs/cgroup; then
        if ! mount -t tmpfs -o uid=0,gid=0,mode=0755 cgroup /sys/fs/cgroup; then
            log 'ERROR: could not mount a tmpfs at /sys/fs/cgroup'

            return 1
        fi
    fi

    # Each enabled controller on its own, except those still sharing a hierarchy (read after the unmount above): those
    # can only be mounted together, e.g. as "cpu,memory", with a link for each ("memory" -> "cpu,memory")
    hierarchies="$(awk '!/^#/ && $4 == 1 {
        if ($2 == 0) { print $1 } else if ($2 in shared) { shared[$2] = shared[$2] "," $1 } else { shared[$2] = $1 }
    } END { for (id in shared) print shared[id] }' /proc/cgroups)"

    for hierarchy in ${hierarchies}; do
        path="/sys/fs/cgroup/${hierarchy}"

        if ! is_mountpoint "${path}"; then
            mkdir -p "${path}"

            if ! mount -t cgroup -o "${hierarchy}" cgroup "${path}"; then
                log "Could not mount the ${hierarchy} cgroup"
                rmdir "${path}" 2>/dev/null

                continue
            fi
        fi

        case "${hierarchy}" in
            *,*)
                for controller in $(echo "${hierarchy}" | tr ',' ' '); do
                    [ -e "/sys/fs/cgroup/${controller}" ] || ln -s "${hierarchy}" "/sys/fs/cgroup/${controller}"
                done
                ;;
        esac
    done

    if ! is_cgroup_setup; then
        log "ERROR: the memory and devices cgroups are not mounted ($(grep cgroup /proc/self/mounts | awk '{print $2 " " $4}' | tr '\n' ';'))"

        return 1
    fi

    log "Mounted cgroups: $(echo ${hierarchies})"
}

# The folder of the memory cgroup hierarchy, as this mount namespace sees it: /sys/fs/cgroup/memory once mount_cgroups
# has run here, otherwise WD's own cpu,memory hierarchy mounted straight at /sys/fs/cgroup (Docker in its own mount
# namespace, see docker_start: the same cgroups, so e.g. /sys/fs/cgroup/docker here is its /sys/fs/cgroup/memory/docker)
memory_cgroup() {
    for dir in /sys/fs/cgroup/memory /sys/fs/cgroup; do
        if [ -f "${dir}/memory.limit_in_bytes" ]; then
            echo "${dir}"

            return 0
        fi
    done

    return 1
}

# The command that starts a program in a new mount namespace (util-linux's or BusyBox's unshare), or nothing
unshare_command() {
    if command -v unshare > /dev/null 2>&1; then
        echo unshare
    elif busybox --list 2>/dev/null | grep -qx unshare; then
        echo 'busybox unshare'
    fi
}

is_docker_setup() {
    if [ "$(readlink /var/lib/docker)" = "${DOCKER_ROOT}" ] \
        && { is_cgroup_setup || { memory_cgroup > /dev/null && [ -n "$(unshare_command)" ]; }; }; then
        log 'Docker is setup'

        return 0
    fi

    log 'Docker is not yet setup'

    return 1
}

# Loads one of the app's own kernel modules, but only on the exact model and a firmware version it was built for: a
# module built for any other kernel could crash it
load_app_module() {
    if lsmod | grep -q "^$1 "; then
        return 0
    fi

    model="$(cat /usr/local/modules/files/model 2>/dev/null)"
    model="${model#WD}"
    firmware="$(cat /etc/version 2>/dev/null)"
    module="${MODULES_PATH}/${model}/$1.ko"

    if [ ! -f "${module}" ]; then
        log "Not loading $1: no module built for ${model}"

        return 1
    fi

    fits="${MODULES_PATH}/${model}/firmware"

    if ! grep -qxF "${firmware}" "${fits}"; then
        message="Not loading $1: built for firmware $(tr '\n' ',' < "${fits}" | sed 's/,/, /g')"
        log "${message}but this is firmware ${firmware} (update the app, once a version for it is out)"

        return 1
    fi

    # A marker that only survives if loading crashed the NAS, so that it isn't tried again on the next start (e.g. boot)
    marker="${DOCKER_ROOT}/.loading-$1"

    if [ -f "${marker}" ]; then
        log "Not loading $1: a previous attempt never finished (the NAS may have crashed). Delete ${marker} to try again"

        return 1
    fi

    log "Loading: $1 (built for ${model} firmware ${firmware})"
    touch "${marker}" && sync

    if ! insmod "${module}"; then
        log " - failed to load $1"
        rm -f "${marker}"

        return 1
    fi
    rm -f "${marker}"
}

# Prints the PID of the running Docker daemon (if any)
docker_pid() {
    pid="$(cat ${DOCKER_PID_FILE} 2>/dev/null)"

    if [ -n "${pid}" ] && kill -0 "${pid}" 2>/dev/null; then
        echo "${pid}"
    else
        pidof dockerd
    fi
}

# Waits up to $2 seconds for process $1 to exit
wait_for_exit() {
    waited=0

    while kill -0 "$1" 2>/dev/null; do
        if [ ${waited} -ge $2 ]; then
            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done

    return 0
}

docker_setup() {
    is_docker_setup && return 0

    log 'Setting up docker'

    # Ensure that we have a Docker directory
    mkdir -p "${DOCKER_ROOT}"

    if [ "$(readlink /var/lib/docker)" = "${DOCKER_ROOT}" ]; then
        log 'Found Docker symlink'
    else
        log "Creating Docker symlink: /var/lib/docker -> ${DOCKER_ROOT}"
        rm -f /var/lib/docker
        ln -sf "${DOCKER_ROOT}" /var/lib/docker
    fi

    # For iptables
    if [ ! -e /usr/lib/xtables ]; then
        ln -s /usr/local/modules/usrlib/xtables /usr/lib/xtables
    fi

    if [ ! -L /usr/sbin/mkfs.ext4 ]; then
        ln -s /usr/bin/mke2fs /usr/sbin/mkfs.ext4
    fi

    if ! lsmod | grep -q '^ipv6 '; then
        log 'Loading ipv6'
        insmod /usr/local/modules/driver/ipv6.ko disable_ipv6=1
    fi

    log 'Loading drivers'

    drivers="
		exportfs
		nf_conntrack
		nf_nat
		nf_defrag_ipv4
		nf_conntrack_ipv4
		nf_nat_ipv4
		x_tables
		xt_conntrack
		xt_addrtype
		xt_tcpudp
		xt_nat
		nf_nat_masquerade_ipv4
		ipt_MASQUERADE
		ip_tables
		iptable_filter
		iptable_nat
		llc
		stp
		bridge
		br_netfilter
	"

    for driver in ${drivers}; do
        if ! lsmod | grep -qw "^${driver}"; then
            log "Loading: ${driver}"

            if ! insmod "/usr/local/modules/driver/${driver}.ko" ; then
                log " - failed to load ${driver}"
            fi
        else
            log "${driver} already loaded"
        fi
    done

    # The app's own modules: overlay (for containerd's overlayfs image storage) and iptable_raw (see docker_start)
    load_app_module overlay
    load_app_module iptable_raw

    # Where WD's cgroup mount can't be unmounted (it's busy on the EX4100), Docker unmounts it in its own mount namespace
    # instead, where only Docker sees the change (see docker_start)
    log 'Setting up cgroup'

    if ! mount_cgroups; then
        if memory_cgroup > /dev/null && [ -n "$(unshare_command)" ]; then
            log "Docker will mount the cgroups in its own mount namespace instead (the NAS's own mounts stay as they are)"
        else
            log 'ERROR: no memory cgroup, or no unshare command to give Docker its own mount namespace'
        fi
    fi

    # On Yosemite /dev/pts is not mounted; required for Docker container tty
    if [ ! -d /dev/pts ]; then
        mkdir /dev/pts
        mount -t devpts devpts /dev/pts
    fi
}

docker_start() {
    pid="$(docker_pid)"

    if [ -n "${pid}" ]; then
        log "Docker is already running with PID: ${pid}"

        return 0
    fi

    if ! is_docker_setup; then
        log "Docker is not setup! Run docker/daemon.sh setup"

        return 1
    fi

    # Clear any mounts left behind by a previous Docker that didn't shut down cleanly
    dm_cleanup
    set_docker_cgroup

    # Docker 28+ uses the iptables "raw" table to stop other machines reaching container ports that aren't published.
    # Without it (no iptable_raw module) containers can't start at all, so fall back to running without those rules
    if ! iptables -t raw -L -n > /dev/null 2>&1; then
        log 'WARNING: no iptables raw table (iptable_raw module), so Docker runs without its direct access filtering'
        export DOCKER_INSECURE_NO_IPTABLES_RAW=1
    fi

    # Images are stored by containerd (daemon.json turns its image store on: Docker would otherwise keep the older one on
    # a NAS that already used it). It lays them out with overlay when the overlay module is loaded, otherwise with
    # "native" (works everywhere, but every image layer is a full copy). Unlike Docker's older store, containerd skips
    # file attributes that WD's ext4 can't store (security.capability), rather than failing to pull such images. native
    # has to be asked for: Docker uses containerd's overlayfs by default, even without the overlay file system
    storage=''

    if grep -q "overlay$" /proc/filesystems; then
        log 'Image storage: containerd with overlayfs'
    else
        log 'Image storage: containerd with native (no overlay module: every image layer is a full copy)'
        storage='--storage-driver=native'
    fi

    # Images and containers from Docker's older image store (overlay2 or vfs) stay on disk, but are no longer used
    for old in overlay2 vfs; do
        if [ -d "${DOCKER_ROOT}/${old}" ]; then
            log "Note: images and containers from Docker's older ${old} store aren't used any more: pull or create them again, then delete ${DOCKER_ROOT}/${old} and ${DOCKER_ROOT}/image/${old} to free their space"
        fi
    done

    # runc needs the cgroup layout mount_cgroups makes. Where WD's cgroup mount couldn't be unmounted for it, dockerd
    # gets its own mount namespace ("daemon.sh namespace"), where it can be: a slave of the NAS's, so mounts made later
    # (e.g. USB drives) still reach containers, while nothing mounted there (cgroups, containers) shows outside
    if is_cgroup_setup; then
        set -- "${DOCKERD}"
    else
        log "Starting dockerd in its own mount namespace (the cgroups at /sys/fs/cgroup can't be changed for it here)"
        set -- $(unshare_command) -m --propagation slave "${APP_PATH}/daemon.sh" namespace
    fi

    # Join the memory cgroup before starting the daemon, so that containerd and all containers are limited too
    log "Starting dockerd (log: ${DOCKER_LOG})"
    sh -c 'echo $$ > "$0" 2>/dev/null; exec "$@"' "$(memory_cgroup)/docker/tasks" "$@" --ip-masq=true \
        --config-file "${DOCKER_CONFIG_FILE}" ${storage} >> "${DOCKER_LOG}" 2>&1 &
    pid=$!

    # Wait for the daemon to accept commands
    waited=0

    until ${DOCKER} info > /dev/null 2>&1; do
        if ! kill -0 "${pid}" 2>/dev/null; then
            log "Docker exited during startup, see: ${DOCKER_LOG}"

            return 1
        fi

        if [ ${waited} -ge 60 ]; then
            log "Docker did not become ready within 60 seconds, see: ${DOCKER_LOG}"

            return 1
        fi
        sleep 1
        waited=$((waited + 1))
    done

    log "Docker is running with PID: ${pid}"
}

docker_stop() {
    # Stop docker, which stops its containers itself (each within its own stop timeout), and wait for it (and the
    # containerd it manages) to exit before anything is unmounted. Not "docker stop": containers stopped that way count
    # as stopped by the user, so those with "restart: unless-stopped" (e.g. the Store's recipes) wouldn't start again
    pid="$(docker_pid)"
    containerd_pids="$(docker_containerd_pids "${pid}")"

    if [ -n "${pid}" ]; then
        log "Stopping Docker PID: ${pid} (and its containers: $(echo $(${DOCKER} ps -q 2>/dev/null)))"
        kill "${pid}"

        if ! wait_for_exit "${pid}" 90; then
            log 'Docker did not stop within 90 seconds, killing it'
            kill -9 "${pid}" 2>/dev/null
            wait_for_exit "${pid}" 5
        fi
    fi

    # Only Docker's own containerd: others (e.g. the k3s app's) aren't Docker's to stop
    for pid in ${containerd_pids}; do
        wait_for_exit "${pid}" 10 || kill -9 "${pid}" 2>/dev/null
    done
}

# The containerd that dockerd started: from its pid file, or a containerd whose parent is dockerd (its PID is given)
docker_containerd_pids() {
    pid="$(cat /var/run/docker/containerd/containerd.pid 2>/dev/null)"

    if [ -n "${pid}" ] && [ "$(cat "/proc/${pid}/comm" 2>/dev/null)" = containerd ]; then
        echo "${pid}"
    fi

    if [ -n "$1" ]; then
        for pid in $(pidof containerd); do
            # Field 4 of /proc/<pid>/stat is the parent's PID (field 2, the name, has no spaces here)
            if [ "$(awk '{print $4}' "/proc/${pid}/stat" 2>/dev/null)" = "$1" ]; then
                echo "${pid}"
            fi
        done
    fi
}

dm_cleanup() {
    grep 'shm.*docker' /proc/self/mounts | awk '{print $2}' | while read -r mnt; do
        log "shm_cleanup: ${mnt}"
        umount "${mnt}"
    done

    # Unmount anything inside the Docker directory (deepest first), then the directory itself
    path="$(readlink -f /var/lib/docker)"

    if [ -n "${path}" ]; then
        awk '{print $2}' /proc/self/mounts | grep "^${path}/" | sort -r | while read -r mnt; do
            log "Unmounting: ${mnt}"
            umount "${mnt}"
        done

        if is_mountpoint "${path}"; then
            log "Unmounting: ${path}"
            umount "${path}"
        fi
    fi
}

docker_cleanup() {
    log 'Cleaning up Docker'

    dm_cleanup

    # The cgroups are left mounted: WD's cgroupfs-umount would also try to unmount WD's own cgroup at /sys/fs/cgroup,
    # where Docker ran in its own mount namespace (and where it didn't, nothing would put WD's back: the NAS and other
    # apps, e.g. k3s, would be left without any). The next start finds them already set up
}

# The share of the NAS's memory that Docker and all its containers may use, in percent: the one chosen on the management
# page (saved in _docker/memory_limit), otherwise half - a third on devices with 1GB or less
docker_memory_percent() {
    percent="$(cat "${DOCKER_ROOT}/memory_limit" 2>/dev/null)"

    case "${percent}" in
        [1-9][0-9])
            echo "${percent}"

            return
            ;;
    esac

    if [ "$1" -gt 1048576 ]; then
        echo 50
    else
        echo 33
    fi
}

set_docker_cgroup() {
    mem_quota=0
    mem_total_kb=`grep MemTotal /proc/meminfo 2>/dev/null | awk '{print $2}'`

    case "${mem_total_kb}" in
        ''|*[!0-9]*)
            log "Failed to get total memory!"

            return 1
            ;;
    esac

    mem_percent="$(docker_memory_percent "${mem_total_kb}")"
    mem_quota=$((mem_total_kb * mem_percent / 100))

    log "Total RAM: ${mem_total_kb} KB"

    if ! memory="$(memory_cgroup)"; then
        log 'No memory cgroup mounted'

        return 1
    fi

    log "Creating ${memory}/docker"
    mkdir -p "${memory}/docker"
    log "Docker quota: ${mem_quota} KB (${mem_percent}%)"

    # Can fail while Docker is running, if its containers already use more than a lower limit and can't give it back
    if ! echo "${mem_quota}K" > "${memory}/docker/memory.limit_in_bytes"; then
        log "Could not set the memory quota (in use: $(cat "${memory}/docker/memory.usage_in_bytes") bytes)"

        return 1
    fi
    # Docker and all containers use the same memory limit
    echo 1 > "${memory}/docker/memory.use_hierarchy" 2>/dev/null
    log "Set memory quota for docker: $(cat "${memory}/docker/memory.limit_in_bytes")"
}

case $1 in
    start)
        log 'Starting Docker'
        docker_start || exit 1
        ;;
    stop)
        docker_stop
        ;;
    status)
        pid="$(docker_pid)"
        docker_mounts="$(grep docker /proc/self/mounts)"

        if [ -z "${pid}" ]; then
            log "Docker is not running!"

            if [ -n "${docker_mounts}" ]; then
                log "Found mounts: ${docker_mounts}"
            fi

            exit 1
        else
            log "Docker is running with PID: ${pid}"
        fi
        ;;
    setup)
        docker_setup
        ;;
    issetup)
        if ! is_docker_setup ; then
            exit 1
        fi
        ;;
    shutdown)
        docker_stop
        docker_cleanup
        ;;
    namespace)
        # Run by docker_start in dockerd's own mount namespace: mounts the cgroups there, then becomes dockerd
        shift
        mount_cgroups || exit 1
        exec "${DOCKERD}" "$@"
        ;;
    memory)
        # Applies the memory limit (e.g. after it was changed on the management page) without restarting Docker
        set_docker_cgroup || exit 1
        ;;
    *)
        log "Invalid command!"

        exit 1
        ;;
esac
