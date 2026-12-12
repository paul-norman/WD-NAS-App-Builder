#!/bin/bash

# Prepares FileBrowser Quantum for the NAS - for the Intel models and the ARM ones: its official static release for each
# (checked against the SHA256 pinned here), plus a fully static build of:
#  - fb_runas: switches to the app's own user (the NAS has no su or similar) before running it
#
# The releases are packed with UPX, which unpacks the whole program into memory at every start (and doesn't run on the
# ARM models' kernels, with their large memory pages): they're unpacked here, once. The ARM models' helper is
# cross-compiled with Zig for their ARMv7 processors (hard-float), and every ARM program checked with QEMU's emulator.

set -e
set -o pipefail
set -x

VERSION=2.1.0
# Each architecture's release (GitHub's digest of each file, on the release page)
FILEBROWSER_SHA256=d63373fdb96c0b466f28a06a87bf4694c78c59cbe1830f8b36b091c9e367687a
FILEBROWSER_ARMHF_SHA256=c60bab6260aa324070f70d4c8d6c6f6e50faa402b32dca82aa8eedc374a040e0
# The architectures built (each into packages/static/filebrowser/<version>/<arch>)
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

# Downloads FileBrowser Quantum's release for an architecture into the current folder, unpacked, as ./filebrowser.
#
# $1 arch The architecture (amd64 or armhf)
function build_filebrowser() {
    if [ "$1" = armhf ]; then
        sh /data/static/fetch.sh \
            "https://github.com/gtsteffaniak/filebrowser/releases/download/v${VERSION}-stable/linux-armv7-filebrowser" \
            filebrowser "${FILEBROWSER_ARMHF_SHA256}"
    else
        sh /data/static/fetch.sh \
            "https://github.com/gtsteffaniak/filebrowser/releases/download/v${VERSION}-stable/linux-amd64-filebrowser" \
            filebrowser "${FILEBROWSER_SHA256}"
    fi

    upx -q -d filebrowser
    chmod 755 filebrowser
}

# Builds the run-as helper for an architecture in the current folder.
#
# $1 arch The architecture (amd64 or armhf)
function build_runas() {
    cat > fb_runas.c <<'C'
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// Run by root: switches to the given user and group (dropping all others), then runs the program
int main(int argc, char **argv) {
	if (argc < 4) {
		fprintf(stderr, "Usage: fb_runas <uid> <gid> <program> [arguments...]\n");
		return 2;
	}
	uid_t uid = (uid_t)strtoul(argv[1], NULL, 10);
	gid_t gid = (gid_t)strtoul(argv[2], NULL, 10);
	if (setgroups(0, NULL) != 0 || setgid(gid) != 0 || setuid(uid) != 0) {
		perror("fb_runas: could not switch user");
		return 1;
	}
	execv(argv[3], &argv[3]);
	perror("fb_runas: could not run the program");
	return 127;
}
C
    cc_for "$1" -o fb_runas fb_runas.c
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
        build_filebrowser ${arch}
        build_runas ${arch}

        output=/data/packages/static/filebrowser/${VERSION}/${arch}
        rm -rf ${output}
        mkdir -p ${output}
        cp filebrowser fb_runas ${output}/
        run_for ${arch} ${output}/filebrowser version > version.txt
        grep -q "Version.*: v${VERSION}-stable" version.txt
        # (no arguments: it says how to use it, and fails - showing that it runs)
        usage="$(run_for ${arch} ${output}/fb_runas 2>&1 || true)"
        echo "${usage}" | grep -q 'Usage: fb_runas'
        du -sh ${output}
    done

    # Create a latest release file for ease of use in packages
    LATEST_PATH=/data/packages/static/filebrowser/latest
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}

    chown -R "${HOST_IDS:-1000:1000}" /data/packages
}

run
