#!/bin/bash

# Prepares TubeHaus (a private YouTube client: its server and its web app) for the NAS's Intel models: its server
# (Python, standard library only) and web app from its release's source, in their own Python (a portable,
# relocatable build, python-build-standalone's), with:
#  - Deno (from its Python package): runs TubeHaus's SABR helper (YouTube's web player streams, with their "proof of
#    origin" tokens) and yt-dlp's EJS solver (YouTube's player challenges)
#  - yt-dlp and its EJS solver: TubeHaus's live streams
#  - ffmpeg and ffprobe, built here statically for what TubeHaus asks of them: joining a saved video's picture, sound
#    and captions into one file, streams copied as they are - no network and no video encoders
#  - tubehaus_runas: switches to TubeHaus's own user (the NAS has no su or similar) before running it
#
# Only for the Intel models: Deno has no 32-bit ARM build. Left out (all optional upstream): Cloudflare WARP (a way
# round YouTube refusing cloud servers' addresses - not needed at home), bgutil-pot (PO tokens for yt-dlp's live
# streams: its release needs glibc 2.34, the NAS has 2.31) and whisper.cpp (live captions: too slow without AVX). The
# build is checked by starting TubeHaus (with the app's front, apps/tubehaus/front.py) and asking it for its pages,
# its health and its SABR helper.

set -e
set -o pipefail
set -x

VERSION=3.1.1
# TubeHaus's release has no source archive of its own: GitHub's archive of its tag, pinned here
TUBEHAUS_SHA256=62775c9d669c76bc8953ae705ff587c37efbfda8bb368c8c53b3ceca355a828d
PYTHON_VERSION=3.14.10
PYTHON_RELEASE=20261026
PYTHON_SHA256=4d3c16c59ed0802a3d1d34d8bce504b15ceeaff39d62dadecc6a9fa803412aed
UV_VERSION=0.13.6
UV_SHA256=5d61f26b6c7213779eda90edc6971ea6b0b796bfb8d49a574c8ad69b59838548
# The Python packages (wheels from PyPI, each pinned by its SHA256)
DENO_VERSION=2.9.8
DENO_SHA256=b1d1318e7deda8efd593aefa8b565a827fe71cf83aeff09d3a5ceb047444ca18
YTDLP_VERSION=2026.11.23
YTDLP_SHA256=e9188e0c559905f7ee05acc1ba0b6fb3f310e7565bf6dea5f62b5300e0775e35
EJS_VERSION=0.8.0
EJS_SHA256=79300e5fca7f937a1eeede11f0456862c1b41107ce1d726871e0207424f4bdb4
# The certificate authorities its Python trusts (the app points SSL_CERT_FILE at them: Python looks in /etc/ssl, where
# the NAS has none)
CERTIFI_VERSION=2026.11.20
CERTIFI_SHA256=7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f
# ffmpeg (as the MeTube app's)
FFMPEG_VERSION=9.0.2
FFMPEG_SHA256=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
# The newest glibc symbol version the NAS has (OS5's Intel models: glibc 2.31)
NAS_GLIBC=2.31

BUILD_PATH=/build
SRC=${BUILD_PATH}/src
# Built here, then copied to OUTPUT once checked (build_static.sh takes an output folder that isn't empty as built)
STAGE=${BUILD_PATH}/out
OUTPUT=/data/packages/static/tubehaus/${VERSION}/amd64
# The app's front (serves the web app and asks the server who may come in), used by the check
FRONT=/data/apps/tubehaus/front.py

# Downloads a file into the current folder and checks it against its SHA256.
#
# $1 url    Its address
# $2 file   Where it goes
# $3 sha256 Its SHA256
# $4...     Other addresses with the very same file
function fetch() {
    sh /data/static/fetch.sh "$@"
}

# Downloads everything into ${BUILD_PATH}, and puts uv on the PATH.
function prepare() {
    cd ${BUILD_PATH}
    fetch "https://github.com/biolend83/tubehaus/archive/refs/tags/v${VERSION}.tar.gz" tubehaus.tar.gz \
        ${TUBEHAUS_SHA256}
    fetch "https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_RELEASE}/cpython-${PYTHON_VERSION}+${PYTHON_RELEASE}-x86_64-unknown-linux-gnu-install_only_stripped.tar.gz" \
        python.tar.gz ${PYTHON_SHA256}
    fetch "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-musl.tar.gz" \
        uv.tar.gz ${UV_SHA256}
    # (Debian's and Alpine's copies of the very same file, if ffmpeg.org is down)
    fetch "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz" ffmpeg.tar.xz ${FFMPEG_SHA256} \
        "https://deb.debian.org/debian/pool/main/f/ffmpeg/ffmpeg_${FFMPEG_VERSION}.orig.tar.xz" \
        "https://distfiles.alpinelinux.org/distfiles/edge/ffmpeg-${FFMPEG_VERSION}.tar.xz"

    tar -xzf uv.tar.gz
    export PATH="${BUILD_PATH}/uv-x86_64-unknown-linux-musl:${PATH}"

    tar -xzf tubehaus.tar.gz
    mv tubehaus-${VERSION} tubehaus
}

# Makes the app's changes to TubeHaus's server, checking that each was made: its kept-open connections to YouTube
# (InnerTube's, and the live segments') are reused only while YouTube still keeps them (it closes one idle for about a
# minute), and a request that met a connection YouTube had closed is tried again on a new one - not on another kept one,
# which after a quiet spell is closed too ("No connection to YouTube (RemoteDisconnected(...))"). And YouTube's
# rate limit ("This content isn't available, try again later") pauses its pre-loading, as its bot check does.
#
# $1 folder Its source
function patch_source() {
    # (with its own Python: the build machine has none)
    ${STAGE}/python/bin/python3 - "$1" <<'PY'
import sys

source = sys.argv[1]


def patch(path, old, new):
    """
    Replaces a part of a source file, which must be there exactly once.

    :param str path: The file, in the source
    :param str old:  What it has
    :param str new:  What it gets instead
    """
    path = f"{source}/{path}"

    with open(path, encoding="utf-8") as file:
        text = file.read()

    if text.count(old) != 1:
        sys.exit(f"{path}: the part to change isn't there (once)")

    with open(path, "w", encoding="utf-8") as file:
        file.write(text.replace(old, new))


# (since 3.1.0 its server is a package of modules, server/tubehaus/)
CLIENT = "server/tubehaus/youtube/client.py"
LIVE_PULL = "server/tubehaus/streams/live_pull.py"
WARP = "server/tubehaus/core/warp.py"

# InnerTube's connections: kept with the time they were last used, and dropped when idle too long (since 2.10.0 a
# retry is on a new one upstream too)
patch(
    CLIENT,
    """def _it_conn(timeout, fresh=False):
    if not fresh:
        try:
            c = _it_idle.get_nowait()
            c.timeout = timeout
            if c.sock:
                c.sock.settimeout(timeout)
            return c, True
        except queue.Empty:
            pass
""",
    """def _it_conn(timeout, fresh=False):
    now = time.time()
    while not fresh:
        try:
            at, c = _it_idle.get_nowait()
        except queue.Empty:
            break
        if now - at < 45 and c.sock:
            c.timeout = timeout
            c.sock.settimeout(timeout)
            return c, True
        c.close()
""",
)
patch(
    CLIENT,
    "            _it_idle.put(c)\n",
    "            _it_idle.put((time.time(), c))\n",
)
# The live segments' connections: a retry always on a new one
patch(
    LIVE_PULL,
    "                c = lst.pop() if lst else None\n            fresh = c is None\n",
    "                c = lst.pop() if lst and not attempt else None\n"
    "            fresh = c is None\n",
)
# YouTube's "This content isn't available, try again later" (the address rate-limited for up to an hour, as yt-dlp
# reads it) counts as being refused as a bot: pre-loading stops for a while instead of keeping the address limited
patch(
    WARP,
    """            or "protect our community" in text
""",
    """            or "protect our community" in text \\
            or "content isn't available, try again later" in text.replace("\\u2019", "'")
""",
)
PY
}

# Builds ffmpeg and ffprobe into ${SRC}/ffmpeg-out.
function build_ffmpeg() {
    mkdir -p ${SRC}
    cd ${SRC}
    tar -xJf ${BUILD_PATH}/ffmpeg.tar.xz
    cd ffmpeg-${FFMPEG_VERSION}
    # What TubeHaus's offline save runs: a video's picture (MP4 or WebM), its sound (M4A or WebM) and its captions
    # (WebVTT) joined into one MP4 / M4A / WebM file, picture and sound copied as they are, captions as MP4's own
    # (mov_text) or WebVTT - local files only; and a test pattern input with two small encoders (lavfi: testsrc, sine;
    # MJPEG, AAC), for the check
    ./configure --prefix=${SRC}/ffmpeg-out \
        --extra-ldflags=-static \
        --disable-everything --disable-doc --disable-debug --disable-ffplay --disable-network --disable-autodetect \
        --enable-avdevice --enable-indev=lavfi --disable-x86asm --enable-static --disable-shared --enable-zlib \
        --enable-protocol=file,pipe \
        --enable-demuxer=aac,mov,matroska,webvtt,srt,ogg,mp3 \
        --enable-decoder=wrapped_avframe,pcm_s16le,webvtt,srt,subrip,movtext,ass,aac,opus,vorbis,mjpeg \
        --enable-encoder=movtext,webvtt,ass,srt,subrip,aac,mjpeg \
        --enable-muxer=mp4,ipod,mov,webm,matroska,webvtt,null \
        --enable-parser=aac,av1,h264,hevc,opus,vorbis,vp8,vp9,mjpeg \
        --enable-bsfs \
        --enable-filter=aformat,anull,aresample,format,null,scale,testsrc,sine \
        --enable-swscale
    make -j "$(nproc)"
    make install
}

# Puts Python with TubeHaus's packages into ${STAGE}/python, and TubeHaus itself (its server, with its SABR helper and
# EJS solver, and its web app - stamped with its version, as its own release does) into ${STAGE}/tubehaus.
function build_python() {
    local lib=${STAGE}/python/lib/python3.14

    cd ${STAGE}
    tar -xzf ${BUILD_PATH}/python.tar.gz

    cat > ${BUILD_PATH}/requirements.txt <<EOF
deno==${DENO_VERSION} --hash=sha256:${DENO_SHA256}
yt-dlp==${YTDLP_VERSION} --hash=sha256:${YTDLP_SHA256}
yt-dlp-ejs==${EJS_VERSION} --hash=sha256:${EJS_SHA256}
certifi==${CERTIFI_VERSION} --hash=sha256:${CERTIFI_SHA256}
EOF
    uv pip install --python ${STAGE}/python/bin/python3 --break-system-packages --only-binary :all: --no-deps \
        --python-platform x86_64-manylinux_${NAS_GLIBC/./_} --require-hashes -r ${BUILD_PATH}/requirements.txt

    # Not needed by a server: IDLE and Tk (a desktop GUI), the tests, pip, and the terminal database - whose folders
    # differ only in case, which a Windows drive holding the repository can't store
    rm -rf ${lib}/idlelib ${lib}/tkinter ${lib}/turtledemo ${lib}/test ${lib}/site-packages/pip* \
        ${STAGE}/python/lib/tcl* ${STAGE}/python/lib/tk* ${STAGE}/python/lib/libtcl* ${STAGE}/python/lib/libtk* ${STAGE}/python/lib/itcl* \
        ${STAGE}/python/lib/thread* ${STAGE}/python/share/terminfo ${STAGE}/python/bin/idle3* ${STAGE}/python/bin/pip*
    rm -f ${lib}/lib-dynload/_tkinter*

    patch_source ${BUILD_PATH}/tubehaus
    cd ${BUILD_PATH}/tubehaus
    mkdir -p ${STAGE}/tubehaus
    cp -a server web LICENSE ${STAGE}/tubehaus/
    # (only the bundle runs: the files that build it stay out)
    rm -rf ${STAGE}/tubehaus/server/sabr/build
    # (web/old/: the same app for older TVs' browsers)
    sed -i "s/__V__/${VERSION}/g" ${STAGE}/tubehaus/web/index.html ${STAGE}/tubehaus/web/old/index.html
    printf '%s\n' "${VERSION}" > ${STAGE}/version

    # Its compiled bytecode, made now for a faster start (the app's folder isn't writable by its user)
    ${STAGE}/python/bin/python3 -m compileall -q ${STAGE}/tubehaus/server ${lib} > /dev/null || true
}

# Puts the programs TubeHaus runs into ${STAGE}/bin (the app puts it first on TubeHaus's PATH): ffmpeg, ffprobe, Deno
# and yt-dlp; and builds the run-as helper.
function build_programs() {
    local deno

    mkdir -p ${STAGE}/bin
    cp ${SRC}/ffmpeg-out/bin/ffmpeg ${SRC}/ffmpeg-out/bin/ffprobe ${STAGE}/bin/
    strip ${STAGE}/bin/ffmpeg ${STAGE}/bin/ffprobe

    # (Deno's own program, out of its Python package - which nothing here imports: TubeHaus and yt-dlp look for deno
    # on the PATH - so that it's at a path that doesn't change with Deno's version, and no link is needed)
    deno="$(find ${STAGE}/python -type f -name deno -perm -u+x -print -quit)"
    [ -n "${deno}" ]
    mv "${deno}" ${STAGE}/bin/deno
    # (yt-dlp's own script names the Python it was installed with: run it with this one, wherever the app is)
    printf '#!/bin/sh\nexec "$(dirname "$(readlink -f "$0")")/../python/bin/python3" -m yt_dlp "$@"\n' \
        > ${STAGE}/bin/yt-dlp
    chmod 755 ${STAGE}/bin/yt-dlp

    cd ${BUILD_PATH}
    cat > tubehaus_runas.c <<'C'
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Run by root: switches to the given user and group, with the given extra groups (a comma-separated list, or -), then
// runs the program
int main(int argc, char **argv) {
	if (argc < 5) {
		fprintf(stderr, "Usage: tubehaus_runas <uid> <gid> <groups|-> <program> [arguments...]\n");
		return 2;
	}
	uid_t uid = (uid_t)strtoul(argv[1], NULL, 10);
	gid_t gid = (gid_t)strtoul(argv[2], NULL, 10);
	gid_t groups[32];
	int count = 0;
	if (argv[3][0] != '-') {
		for (char *part = strtok(argv[3], ","); part && count < 32; part = strtok(NULL, ",")) {
			groups[count++] = (gid_t)strtoul(part, NULL, 10);
		}
	}
	if (setgroups(count, groups) != 0 || setgid(gid) != 0 || setuid(uid) != 0) {
		perror("tubehaus_runas: could not switch user");
		return 1;
	}
	execv(argv[4], &argv[4]);
	perror("tubehaus_runas: could not run the program");
	return 127;
}
C
    gcc -O2 -static -s -o ${STAGE}/tubehaus_runas tubehaus_runas.c
    rm tubehaus_runas.c
}

# Checks that nothing needs a newer glibc than the NAS's.
function check_glibc() {
    local found=0
    local file version

    while read -r file; do
        head -c 4 "${file}" | grep -q ELF || continue

        for version in $(objdump -T "${file}" 2>/dev/null | grep -o 'GLIBC_2\.[0-9]*' | sort -u); do
            if [ "${version#GLIBC_2.}" -gt "${NAS_GLIBC#2.}" ]; then
                echo "${file} needs ${version}"
                found=1
            fi
        done
    done < <(find ${STAGE} -type f \( -name '*.so*' -o -perm -u+x \))

    if [ ${found} = 1 ]; then
        echo "Something needs a newer glibc than the NAS's (${NAS_GLIBC})"

        exit 1
    fi
}

# Checks the build: the programs run, ffmpeg joins a saved video as TubeHaus asks it to, and TubeHaus - started with
# the app's front in a scratch folder, YouTube not asked - serves its pages, answers its health check, makes its setup
# code and starts its SABR helper (with Deno).
function check() {
    local data=${BUILD_PATH}/check
    local python=${STAGE}/python/bin/python3
    local pid attempt result

    export PATH="${STAGE}/bin:${PATH}"
    ffmpeg -hide_banner -version | sed -n 1p
    deno --version
    yt-dlp --version
    ${python} -c 'import yt_dlp_ejs; print("yt-dlp-ejs ok")'
    # (the CAs the app points SSL_CERT_FILE at - with the container's own hidden, as on the NAS, which has none)
    SSL_CERT_FILE=${STAGE}/python/lib/python3.14/site-packages/certifi/cacert.pem SSL_CERT_DIR=/nonexistent \
        ${python} -c 'import ssl; n = ssl.create_default_context().cert_store_stats()["x509_ca"]; assert n > 100, n'
    # (no arguments: it says how to use it, and fails - showing that it runs)
    result="$(${STAGE}/tubehaus_runas 2>&1 || true)"
    echo "${result}" | grep -q 'Usage: tubehaus_runas'

    # Offline save: picture, sound and captions into an MP4, with TubeHaus's own command
    mkdir -p ${data}/save ${data}/state
    ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=duration=3:size=320x240:rate=10 -c:v mjpeg \
        ${data}/save/v.mp4
    ffmpeg -hide_banner -loglevel error -f lavfi -i sine=frequency=440:duration=3 -c:a aac ${data}/save/a.m4a
    printf 'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nHello\n' > ${data}/save/s.vtt
    ffmpeg -v error -y -i ${data}/save/v.mp4 -i ${data}/save/a.m4a -i ${data}/save/s.vtt -map 0:v:0 -map 1:a:0 \
        -map 2:s:0 -c:v copy -c:a copy -c:s mov_text -metadata:s:s:0 title=English -metadata:s:s:0 language=eng \
        -metadata:s:a:0 language=eng -movflags +faststart ${data}/save/out.mp4
    ffprobe -v error -show_entries stream=codec_name -of csv=p=0 ${data}/save/out.mp4 | tr '\n' ' ' \
        | grep -q 'mjpeg aac mov_text'
    ffmpeg -v error -y -i ${data}/save/a.m4a -map 0:a:0 -c copy -movflags +faststart ${data}/save/out.m4a
    ffmpeg -hide_banner -muxers | grep -q ' webm '

    ( cd ${data} && HT_BIND=127.0.0.1 HT_PORT=3011 HT_STATE=${data}/state HT_YT_PROXY= HT_WARP_ROTATE=0 \
        HT_YTDLP=${STAGE}/bin/yt-dlp HT_DENO=${STAGE}/bin/deno HT_JS=${STAGE}/bin/deno HT_SABR_PORT=3033 \
        HT_DOWNLOAD_DIR=${data}/dl HT_PUBLIC_URL=http://127.0.0.1:3011 \
        exec ${python} ${FRONT} ${STAGE}/tubehaus ) > ${data}/tubehaus.log 2>&1 &
    pid=$!

    for attempt in $(seq 1 60); do
        grep -q 'listening on 127.0.0.1:3033' ${data}/tubehaus.log && break
        sleep 1
    done

    result=0
    curl -sf http://127.0.0.1:3011/api/p/health > /dev/null || result=1
    curl -sf -H 'Accept: text/html' http://127.0.0.1:3011/ | grep -q "app.css?v=${VERSION}" || result=1
    curl -sf -H 'Accept: text/html' http://127.0.0.1:3011/watch?v=aaaaaaaaaaa | grep -q '/y/main.js' || result=1
    curl -sf -o /dev/null http://127.0.0.1:3011/y/app.css || result=1
    curl -sf -H 'Accept: text/html' -A 'Chrome/79.0' http://127.0.0.1:3011/ > ${data}/old.html || result=1
    cmp -s ${data}/old.html ${STAGE}/tubehaus/web/old/index.html || result=1
    curl -sf http://127.0.0.1:3011/login | grep -qi '<html' || result=1
    curl -sf http://127.0.0.1:3011/robots.txt | grep -q 'Disallow: /' || result=1
    [ -s ${data}/state/setup-code.txt ] || result=1
    grep -q 'listening on 127.0.0.1:3033' ${data}/tubehaus.log || result=1

    kill ${pid} 2>/dev/null || true
    wait ${pid} 2>/dev/null || true

    if [ ${result} != 0 ]; then
        cat ${data}/tubehaus.log

        exit 1
    fi
}

function run() {
    if [ -d ${BUILD_PATH} ]; then
        rm -rf ${BUILD_PATH}
    fi
    mkdir -p ${BUILD_PATH}
    mkdir -p ${STAGE}

    prepare
    build_ffmpeg
    build_python
    build_programs
    check_glibc
    check

    rm -rf ${OUTPUT}
    mkdir -p ${OUTPUT}
    cp -a ${STAGE}/. ${OUTPUT}/
    du -sh ${OUTPUT}

    # Create a latest release file for ease of use in packages
    LATEST_PATH=/data/packages/static/tubehaus/latest
    echo -e "\nCreating a latest release file: ${LATEST_PATH}"
    rm -f ${LATEST_PATH}
    printf '%s' "${VERSION}" > ${LATEST_PATH}

    chown -R "${HOST_IDS:-1000:1000}" /data/packages
}

run
