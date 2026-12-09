#!/bin/bash

# Builds kernel modules that WD's Intel kernels lack but Docker needs, from WD's own GPL source for one firmware
# version:
#  - overlay.ko     - the overlay file system, so Docker can use the efficient overlay2 storage driver (instead of vfs)
#  - iptable_raw.ko - the iptables "raw" table, used by Docker 28+ to block access to unpublished container ports
# A module only fits the exact kernel it was built against, so each model gets its own build, and the Docker app only
# loads them on that model running one of the firmware versions in the "firmware" file: this one, and each other one
# whose kernel source is checked to be identical (anything else falls back to vfs)

set -e
set -o pipefail
set -x

# The WD firmware version (and the date in its GPL source file names, see https://download.wdc.com/gpl/)
VERSION=5.33.103
GPL_DATE=20261124
KERNEL_VERSION=linux-4.14.22
# Other firmware versions the modules also fit (<version>_<GPL date>): WD often leaves the kernel alone in a firmware
# update, so owners who haven't updated yet keep the modules. Each one's kernel source is downloaded and must be
# identical to this one's for every model, or the build fails
ALSO_FITS='5.33.102_20260401'
# Models ALSO_FITS isn't checked for (their modules only fit this firmware):
#  - DL2100: WD's 5.33.102 GPL archive for it is truncated (it had no modules before 5.33.103)
ALSO_FITS_SKIP='DL2100'

# Models to build for (as named in WD's GPL file names)
MODELS='PR4100 PR2100 DL4100 DL2100'

# Each model is skipped when its modules already exist, so build_static.sh doesn't skip the whole build
CHECKS_OWN_OUTPUTS=yes

ARCH=$(uname -m)

if [ ${ARCH} = 'x86_64' ]; then
    ARCH='amd64'
else
    ARCH='armhf'
fi

BUILD_PATH=/build
OUTPUT_PATH=/data/packages/static/docker/${VERSION}/${ARCH}

# Downloads one model's GPL source for one firmware version (up to 1.6GB) and keeps only its kernel source, in
# ./${KERNEL_VERSION}.
#
# $1 model   As named in WD's GPL file names (e.g. PR4100)
# $2 version The firmware version and its GPL date (e.g. 5.33.103_20261124)
function fetch_kernel() {
    local gpl_name="WDMyCloud_$1_GPL_v$2"

    wget -q "https://download.wdc.com/gpl/${gpl_name}.tar.gz" -O gpl.tar.gz
    tar -xzf gpl.tar.gz "${gpl_name}/kernel/${KERNEL_VERSION}.tar.gz"
    rm gpl.tar.gz
    tar -xzf "${gpl_name}/kernel/${KERNEL_VERSION}.tar.gz"
    rm -rf "${gpl_name}"
}

# Prints a checksum of the kernel source in ./${KERNEL_VERSION}: its files' paths, contents, links and modes (not their
# times or owners, which differ between WD's archives of the same source).
function kernel_sum() {
    tar -C ${KERNEL_VERSION} --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - . \
        | sha256sum | cut -d' ' -f1
}

function build_model() {
    local model=$1
    local model_path="${BUILD_PATH}/${model}"

    mkdir -p "${model_path}" "${OUTPUT_PATH}/MyCloud${model}"
    cd "${model_path}"
    fetch_kernel "${model}" "${VERSION}_${GPL_DATE}"
    # (kept with the modules: what other firmware versions' kernel source is compared with)
    kernel_sum > "${OUTPUT_PATH}/MyCloud${model}/kernel.sha256"
    cd ${KERNEL_VERSION}

    # Match WD's own kernel build (see xbuild.sh in the kernel source): its in-tree .config, build flags and identity
    export ARCH=x86_64 KCFLAGS='-DWD_CUSTOMIZE' KBUILD_BUILD_USER=kman KBUILD_BUILD_HOST=kmachine

    # Only add the two modules - nothing else in the configuration may change, or the modules may not fit WD's kernel
    cp .config .config.wd
    scripts/config --module OVERLAY_FS --module IP_NF_RAW
    make olddefconfig
    local changes="$(diff <(grep -v '^#' .config.wd | grep . | sort) <(grep -v '^#' .config | grep . | sort) | grep '^[<>]' || true)"

    if [ "${changes}" != "$(printf '> CONFIG_IP_NF_RAW=m\n> CONFIG_OVERLAY_FS=m')" ]; then
        echo "Unexpected kernel configuration changes for ${model}:"
        echo "${changes}"

        exit 1
    fi

    # A full build, so that modpost checks every symbol the modules use is exported by WD's kernel
    make -j"$(nproc)" bzImage modules 2>&1 | tee build.log

    if grep -q 'undefined!' build.log; then
        echo "Modules use symbols that WD's ${model} kernel doesn't export"

        exit 1
    fi

    # Copy to output (named like the NAS's own model file, without any "WD" prefix) and free the space
    cp fs/overlayfs/overlay.ko net/ipv4/netfilter/iptable_raw.ko "${OUTPUT_PATH}/MyCloud${model}/"
    cd /
    rm -rf "${model_path}"
}

function run() {
    # Clean start
    if [ -d ${BUILD_PATH} ]; then
        rm -rf ${BUILD_PATH}
    fi
    mkdir -p ${BUILD_PATH}

    for model in ${MODELS}; do
        local built="${OUTPUT_PATH}/MyCloud${model}"

        if [ -f "${built}/overlay.ko" ] && [ -f "${built}/iptable_raw.ko" ] && [ -f "${built}/kernel.sha256" ]; then
            echo "Kernel modules for ${model} (firmware ${VERSION}) are already built"
            continue
        fi
        build_model "${model}"
    done

    # Each model's firmware versions its modules are only valid for (MyCloud<model>/firmware, one a line): this one, and
    # each one in ALSO_FITS with the same kernel source. A check that passed is remembered outside the modules' folder
    # (checked-<model>-<version>), so that building again doesn't download it again
    for model in ${MODELS}; do
        local firmware="${VERSION}"

        for other in ${ALSO_FITS}; do
            [[ " ${ALSO_FITS_SKIP} " == *" ${model} "* ]] && continue

            local checked="$(dirname ${OUTPUT_PATH})/checked-${model}-${other}"

            if [ ! -f "${checked}" ]; then
                mkdir -p "${BUILD_PATH}/${model}-${other}"
                cd "${BUILD_PATH}/${model}-${other}"
                fetch_kernel "${model}" "${other}"

                if [ "$(kernel_sum)" != "$(cat "${OUTPUT_PATH}/MyCloud${model}/kernel.sha256")" ]; then
                    echo "${model}'s kernel source for firmware ${other%_*} differs from ${VERSION}'s:" \
                        'remove it from ALSO_FITS (or add the model to ALSO_FITS_SKIP)'

                    exit 1
                fi

                cd /
                rm -rf "${BUILD_PATH}/${model}-${other}"
                touch "${checked}"
            fi

            firmware="${firmware}"$'\n'"${other%_*}"
        done

        printf '%s\n' "${firmware}" > "${OUTPUT_PATH}/MyCloud${model}/firmware"
    done

    rm -f "${OUTPUT_PATH}/firmware"

    # Create a latest release file for ease of use in packages
    LATEST_PATH="$(dirname ${OUTPUT_PATH})"
    LATEST_PATH="$(dirname ${LATEST_PATH})/latest"
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}

    chown -R "${HOST_IDS:-1000:1000}" /data/packages
}

run
