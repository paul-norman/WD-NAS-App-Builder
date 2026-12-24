#!/bin/bash

# Prepares Buggregator for the NAS, for the Intel models: its official static release (checked against the SHA256 pinned
# here), plus a build of:
#  - buggregator_front: runs it as the app's own user (the NAS has no su or similar) behind a login, which it doesn't
#    have itself (from front/, with its tests)

set -e
set -o pipefail
set -x

VERSION=2.23.0
# The release's buggregator-linux-amd64, as its checksums.txt publishes it
BUGGREGATOR_SHA256=207f086577f43b187e891f1449f473e4449d39cafaffc77017cb18fbe5cc2a2a

BUILD_PATH=/build
OUTPUT=/data/packages/static/buggregator/${VERSION}/amd64

# Builds the login in front of it in the current folder, once its tests pass.
#
# Returns 0 once built
function build_front() {
    cp /data/static/buggregator/front/* .
    test -z "$(gofmt -l .)"
    go vet ./...
    go test ./...
    CGO_ENABLED=0 GOAMD64=v1 go build -trimpath -ldflags='-s -w' -o buggregator_front .
}

# Starts both as they'll run, on an emulated processor like the NAS's oldest (no AVX), and checks that they answer: the
# interface only with the password, an SMS without.
#
# Returns 0 once checked
function check() {
    local front waited=0

    mkdir -p check/tmp
    chown -R 65534:65534 check
    BUGGREGATOR_PASSWORD=check TMPDIR="${PWD}/check/tmp" DATABASE_DSN="${PWD}/check/data.db" HTTP_ADDR=127.0.0.1:8112 \
        PROXY_ADDR=127.0.0.1:8113 UPDATE_CHECK_ENABLED=false OTLP_GRPC_ADDR=off OTLP_HTTP_ADDR=off \
        qemu-x86_64 -cpu Nehalem "${OUTPUT}/buggregator_front" 65534 65534 127.0.0.1:8111 127.0.0.1:8112 \
        "$(command -v qemu-x86_64)" -cpu Nehalem "${OUTPUT}/buggregator" > check.log 2>&1 &
    front=$!

    until curl -sf -u admin:check http://127.0.0.1:8111/api/version | grep -q "${VERSION}"; do
        if [ ${waited} -ge 60 ]; then
            cat check.log

            return 1
        fi

        sleep 1
        waited=$((waited + 1))
    done

    test "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8111/api/events)" = 401
    curl -sf -d 'From=Check' -d 'To=+15550100' -d 'Body=Code 482913' \
        http://127.0.0.1:8111/2010-04-01/Accounts/AC1/Messages.json | grep -q '"sid":"SM'
    curl -sf -u admin:check http://127.0.0.1:8111/api/events | grep -q 'Code 482913'
    # (stopped, it stops Buggregator and ends well)
    kill ${front}
    wait ${front}
}

function run() {
    # Clean start
    if [ -d ${BUILD_PATH} ]; then
        rm -rf ${BUILD_PATH}
    fi

    mkdir -p ${BUILD_PATH}
    cd ${BUILD_PATH}
    build_front
    sh /data/static/fetch.sh \
        "https://github.com/buggregator/server/releases/download/v${VERSION}/buggregator-linux-amd64" \
        buggregator "${BUGGREGATOR_SHA256}"
    chmod 755 buggregator

    rm -rf ${OUTPUT}
    mkdir -p ${OUTPUT}
    cp buggregator buggregator_front ${OUTPUT}/
    check
    du -sh ${OUTPUT}

    # Create a latest release file for ease of use in packages
    LATEST_PATH=/data/packages/static/buggregator/latest
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}
}

run
