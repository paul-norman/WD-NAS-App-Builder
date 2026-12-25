#!/bin/bash

# Prepares Pocket ID for the NAS - for the Intel models and the ARM ones: its official static release for each (checked
# against the SHA256 pinned here), plus:
#  - pocketid_runas: a fully static helper that switches to the app's own user (the NAS has no su or similar)
#  - ca-certificates.crt: the certificate authorities, for its own HTTPS and email connections (the NAS has none where it
#    looks)
#
# The ARM models' helper is cross-compiled with Zig for their ARMv7 processors (hard-float). Every ARM program is checked
# for their kernels' large memory pages (ci/check_arm_pages.py) and run with QEMU's emulator.

set -e
set -o pipefail
set -x

VERSION=3.4.0
# Each architecture's release (from its checksums.txt)
POCKETID_SHA256=28a7c76402e4103a8812ae9a88a83e1b42eb4fb71a970d0400edcd72f57e805c
POCKETID_ARMHF_SHA256=bb74fc3770303243c03ee13991cc5e88a1f89608767cfb1d901d08beda46b72f
# The architectures built (each into packages/static/pocket-id/<version>/<arch>)
ARCHES='amd64 armhf'

BUILD_PATH=/build

# Compiles a fully static C program for an architecture (stripped): gcc for amd64, Zig for armhf.
#
# $1 arch The architecture (amd64 or armhf)
# $@      The compiler's other arguments
function cc_for() {
    local arch="$1"
    shift

    if [ "${arch}" = armhf ]; then
        zig cc -target arm-linux-musleabihf -mcpu=cortex_a9 -O2 -static -s "$@"
    else
        gcc -O2 -static -s "$@"
    fi
}

# Runs a program built for an architecture here (an ARM one with QEMU's emulator, as a Cortex-A9 - the ARM models'
# processors' kind).
#
# $1 arch The architecture (amd64 or armhf)
# $@      The program and its arguments
function run_for() {
    local arch="$1"
    shift

    if [ "${arch}" = armhf ]; then
        qemu-arm -cpu cortex-a9 "$@"
    else
        "$@"
    fi
}

# Downloads Pocket ID's release for an architecture into the current folder, as ./pocket-id.
#
# $1 arch The architecture (amd64 or armhf)
function download_pocketid() {
    if [ "$1" = armhf ]; then
        sh /data/static/fetch.sh \
            "https://github.com/pocket-id/pocket-id/releases/download/v${VERSION}/pocket-id_linux_armv7" \
            pocket-id "${POCKETID_ARMHF_SHA256}"
    else
        sh /data/static/fetch.sh \
            "https://github.com/pocket-id/pocket-id/releases/download/v${VERSION}/pocket-id_linux_amd64" \
            pocket-id "${POCKETID_SHA256}"
    fi

    chmod 755 pocket-id
}

# Builds the run-as helper for an architecture in the current folder.
#
# $1 arch The architecture (amd64 or armhf)
function build_runas() {
    cat > pocketid_runas.c <<'C'
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// Run by root: switches to the given user and group (dropping all others), then runs the program
int main(int argc, char **argv) {
	if (argc < 4) {
		fprintf(stderr, "Usage: pocketid_runas <uid> <gid> <program> [arguments...]\n");
		return 2;
	}
	uid_t uid = (uid_t)strtoul(argv[1], NULL, 10);
	gid_t gid = (gid_t)strtoul(argv[2], NULL, 10);
	if (setgroups(0, NULL) != 0 || setgid(gid) != 0 || setuid(uid) != 0) {
		perror("pocketid_runas: could not switch user");
		return 1;
	}
	execv(argv[3], &argv[3]);
	perror("pocketid_runas: could not run the program");
	return 127;
}
C
    cc_for "$1" -o pocketid_runas pocketid_runas.c
}

function run() {
    local arch output usage

    # Clean start
    if [ -d ${BUILD_PATH} ]; then
        rm -rf ${BUILD_PATH}
    fi

    for arch in ${ARCHES}; do
        mkdir -p ${BUILD_PATH}/${arch}
        cd ${BUILD_PATH}/${arch}
        download_pocketid ${arch}
        build_runas ${arch}

        output=/data/packages/static/pocket-id/${VERSION}/${arch}
        rm -rf ${output}
        mkdir -p ${output}
        cp pocket-id pocketid_runas /etc/ssl/certs/ca-certificates.crt ${output}/
        [ "${arch}" = armhf ] && python3 /data/ci/check_arm_pages.py ${output}/pocket-id ${output}/pocketid_runas
        [ "$(run_for ${arch} ${output}/pocket-id version)" = "pocket-id ${VERSION}" ]
        # (no arguments: it says how to use it, and fails - showing that it runs)
        usage="$(run_for ${arch} ${output}/pocketid_runas 2>&1 || true)"
        echo "${usage}" | grep -q 'Usage: pocketid_runas'
        du -sh ${output}
    done

    # Create a latest release file for ease of use in packages
    LATEST_PATH=/data/packages/static/pocket-id/latest
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}

    chown -R "${HOST_IDS:-1000:1000}" /data/packages
}

run
