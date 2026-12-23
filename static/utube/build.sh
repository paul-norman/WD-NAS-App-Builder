#!/bin/bash

# Prepares μTube (a private YouTube front end) for the NAS's Intel models: its official release for Linux x64 (one
# self-contained program, compiled with Bun - checked against the SHA256 its release's SHA256SUMS publishes), plus a
# fully static build of:
#  - utube_runas: switches to μTube's own user (the NAS has no su or similar) before running it
#
# Only for the Intel models: μTube has no 32-bit ARM build (Bun has none). Its x64 build runs on processors without AVX,
# such as the PR2100's and PR4100's (checked with QEMU's Nehalem emulation). The build is checked here - in Debian 11,
# with the NAS's glibc - by running it: its version, and its own check of its data folder and workers (--doctor, which
# also asks YouTube: not required to pass here).

set -e
set -o pipefail
set -x

VERSION=1.13.0
# The release's utube-linux-x64, as its SHA256SUMS publishes it
UTUBE_SHA256=de38e4b4a49b82e861ff84ae3a390bef498636c4afa48a853dd43dc9ae5a2ace

BUILD_PATH=/build
OUTPUT=/data/packages/static/utube/${VERSION}/amd64

# Downloads μTube's release into the current folder, as ./utube.
function build_utube() {
    sh /data/static/fetch.sh "https://github.com/paul-norman/uTube/releases/download/v${VERSION}/utube-linux-x64" utube \
        "${UTUBE_SHA256}"
    chmod 755 utube
}

# Builds the run-as helper in the current folder.
function build_runas() {
    cat > utube_runas.c <<'C'
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

// Run by root: switches to the given user and group (dropping all others), then runs the program
int main(int argc, char **argv) {
	if (argc < 4) {
		fprintf(stderr, "Usage: utube_runas <uid> <gid> <program> [arguments...]\n");
		return 2;
	}
	uid_t uid = (uid_t)strtoul(argv[1], NULL, 10);
	gid_t gid = (gid_t)strtoul(argv[2], NULL, 10);
	if (setgroups(0, NULL) != 0 || setgid(gid) != 0 || setuid(uid) != 0) {
		perror("utube_runas: could not switch user");
		return 1;
	}
	execv(argv[3], &argv[3]);
	perror("utube_runas: could not run the program");
	return 127;
}
C
    gcc -O2 -static -s -o utube_runas utube_runas.c
    rm utube_runas.c
}

# Checks the build: μTube's version, its own check (its database and workers in a scratch folder), and the helper.
function check() {
    local usage

    ${OUTPUT}/utube --version | grep -qx "${VERSION}"
    # (YouTube's checks may fail here, e.g. without the internet: only its own parts must pass)
    ${OUTPUT}/utube --doctor --data-dir ${BUILD_PATH}/check > ${BUILD_PATH}/doctor.log 2>&1 || true
    cat ${BUILD_PATH}/doctor.log
    grep -q 'ok    database opens' ${BUILD_PATH}/doctor.log
    grep -q 'ok    the player-script worker runs' ${BUILD_PATH}/doctor.log
    grep -q 'ok    the PO token worker loads' ${BUILD_PATH}/doctor.log
    # (no arguments: it says how to use it, and fails - showing that it runs)
    usage="$(${OUTPUT}/utube_runas 2>&1 || true)"
    echo "${usage}" | grep -q 'Usage: utube_runas'
}

function run() {
    # Clean start
    if [ -d ${BUILD_PATH} ]; then
        rm -rf ${BUILD_PATH}
    fi

    mkdir -p ${BUILD_PATH}
    cd ${BUILD_PATH}
    build_utube
    build_runas

    rm -rf ${OUTPUT}
    mkdir -p ${OUTPUT}
    cp utube utube_runas ${OUTPUT}/
    printf '%s\n' "${VERSION}" > ${OUTPUT}/version
    check
    du -sh ${OUTPUT}

    # Create a latest release file for ease of use in packages
    LATEST_PATH=/data/packages/static/utube/latest
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}

    chown -R "${HOST_IDS:-1000:1000}" /data/packages
}

run
