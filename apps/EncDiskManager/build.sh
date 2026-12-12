#!/usr/bin/env bash
set -Eeuo pipefail

# Standalone Encrypted Disk Manager build orchestrator.
# Builds through an isolated copy of WD-NAS-App-Builder.
# Does not access or modify a NAS.

EDM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_SOURCE="$EDM_ROOT/app"

STAGE="${STAGE_OVERRIDE:-$EDM_ROOT/../EncDiskManager_Staging}"
BUILDER_APP="$STAGE/apps/EncDiskManager"
HELPERS="$STAGE/apps/build_helpers.sh"
APKG_HELPERS="$STAGE/apps/apkg_helpers.sh"

DOCKER_IMAGE="wd_builder:latest"
MODELS=(WDCloud WDMyCloud WDMyCloudMirror WDMyCloudEX4100 WDMyCloudEX2100 MyCloudEX2Ultra MyCloudPR4100 MyCloudPR2100 WDMyCloudDL4100 WDMyCloudDL2100)

VERSION="$(awk -F: '/^Version:/ {
    gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2
}' "$APP_SOURCE/apkg.rc")"

if [[ -z "$VERSION" ]]; then
    echo "ERROR: Could not read app version from app/apkg.rc."
    exit 1
fi

STAGING_BACKUPS="$STAGE/staging-backups"
RELEASE_BACKUPS="$STAGE/release-backups"
STAGE_RELEASE="$STAGE/packages/EncDiskManager/$VERSION"
FINAL_RELEASE="$EDM_ROOT/releases/$VERSION"

STAMP="$(date +%Y%m%d-%H%M%S)"
APP_BACKUP="$STAGING_BACKUPS/EncDiskManager-before-build-$STAMP"
RELEASE_BACKUP="$RELEASE_BACKUPS/$VERSION-before-build-$STAMP"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

echo "Encrypted Disk Manager standalone build"
echo "Version: $VERSION"
echo "Models:  ${MODELS[*]}"
echo "Source:  $APP_SOURCE"
echo "Stage:   $STAGE"

# Validate the source and isolated builder.
[[ -d "$APP_SOURCE" ]] || die "App source directory is missing."
[[ -f "$APP_SOURCE/apkg.rc" ]] || die "app/apkg.rc is missing."
[[ -f "$APP_SOURCE/build.sh" ]] || die "app/build.sh is missing."
[[ -f "$HELPERS" ]] || die "Builder build_helpers.sh is missing."
[[ -f "$APKG_HELPERS" ]] || die "Builder apkg_helpers.sh is missing."
[[ -f "$STAGE/build.sh" ]] || die "Builder root build.sh is missing."
[[ -f "$STAGE/mksapkg-OS5" && ! -L "$STAGE/mksapkg-OS5" ]] || die "Staging packaging utility is missing or a symlink."
[[ -d "$STAGE/apps" ]] || die "Builder apps directory is missing."

# Confirm Docker and the required image before changing staging contents.
command -v sudo >/dev/null || die "sudo is not available."
sudo docker image inspect "$DOCKER_IMAGE" >/dev/null ||
    die "Docker image $DOCKER_IMAGE is unavailable."

# Refuse unexpected paths or a builder workspace that resolves to the
# original WD-NAS-App-Builder checkout.
STAGE_REAL="$(realpath "$STAGE")"
ORIGINAL_BUILDER="$EDM_ROOT/../WD-NAS-App-Builder"

[[ "$STAGE_REAL" != "$(realpath "$ORIGINAL_BUILDER")" ]] ||
    die "Refusing to use the original builder workspace."

[[ "$(basename "$STAGE_REAL")" == EncDiskManager_Staging* ]] ||
    die "Unexpected staging directory."


# Never silently replace an already-published standalone release.
[[ ! -e "$FINAL_RELEASE" ]] ||
    die "Release destination already exists: $FINAL_RELEASE"

mkdir -p "$STAGING_BACKUPS" "$RELEASE_BACKUPS"

# Preserve the existing staging app and release before the builder can
# replace or clean either one.
if [[ -e "$BUILDER_APP" ]]; then
    [[ ! -e "$APP_BACKUP" ]] || die "App backup destination already exists."
    mv "$BUILDER_APP" "$APP_BACKUP"
    echo "Preserved previous staging app: $APP_BACKUP"
fi

if [[ -e "$STAGE_RELEASE" ]]; then
    [[ ! -e "$RELEASE_BACKUP" ]] || die "Release backup destination already exists."
    mkdir -p "$(dirname "$RELEASE_BACKUP")"
    mv "$STAGE_RELEASE" "$RELEASE_BACKUP"
    echo "Preserved previous staging release: $RELEASE_BACKUP"
fi

# Restore the packaging utility permission in the isolated builder only.
chmod a+x "$STAGE/mksapkg-OS5"

# Stage only the NAS-installable runtime payload.
cp -a "$APP_SOURCE" "$BUILDER_APP"
rm -rf -- "$BUILDER_APP/development"
find "$BUILDER_APP" -type f -name '*.sh' -exec chmod a+x {} +
chmod a+x "$BUILDER_APP/bin/usbmount-overlay" "$BUILDER_APP/bin/usbmount-wrapper"

# Check the staged copy is identical to the source, apart from the
# executable permissions applied to shell scripts and excluded development tests.
diff -qr \
    --exclude=build.sh --exclude=development \
    "$APP_SOURCE" "$BUILDER_APP" ||
    die "Staged app differs from standalone app source."

if find "$BUILDER_APP" \
    \( -name .git -o -name development -o -name packages \) \
    -print | grep -q .; then
    die "Unwanted development or Git content found in staged app."
fi

# Run the existing builder. The original builder checkout is not mounted.
echo
echo "Starting Docker build..."

sudo docker run --rm \
    -v "$STAGE:/data" \
    -w /data/apps/EncDiskManager \
    "$DOCKER_IMAGE" \
    /bin/bash -lc './build.sh'

# Require a fresh complete package set before publishing.
PACKAGES=()
for arch in armhf amd64; do
    archive="$STAGE_RELEASE/EncDiskManager_${VERSION}_${arch}.tar.gz"
    [[ -s "$archive" ]] || die "Missing archive: $archive"
    gzip -t "$archive" || die "Archive failed gzip integrity check: $archive"
    listing=$(tar -tzf "$archive") || die "Cannot list archive: $archive"
    if grep -E '(^|/)(\.git|development|packages)(/|$)' <<< "$listing" >/dev/null; then
        die "Archive contains unwanted Git, development or package content."
    fi
    PACKAGES+=("$archive")
done
for model in "${MODELS[@]}"; do
    binary="$STAGE_RELEASE/EncDiskManager_${VERSION}_${model}.bin"
    [[ -s "$binary" ]] || die "Missing model package: $binary"
    PACKAGES+=("$binary")
done

# Verify the build helper restored the app's build script.
[[ -f "$BUILDER_APP/build.sh" ]] ||
    die "Builder did not restore build.sh."
[[ ! -f "$STAGE/apps/build_EncDiskManager.sh" ]] ||
    die "Temporary build script remains in builder apps directory."

# Publish into a new release directory without replacing existing releases.
PUBLISH_TMP="$EDM_ROOT/releases/.${VERSION}.tmp-$STAMP"
[[ ! -e "$PUBLISH_TMP" ]] || die "Temporary publish directory already exists."

mkdir -p "$PUBLISH_TMP"
cp -a "${PACKAGES[@]}" "$PUBLISH_TMP/"
(
    cd "$PUBLISH_TMP"
    sha256sum *.bin *.tar.gz > SHA256SUMS.txt
    sha256sum -c SHA256SUMS.txt
)

mkdir -p "$EDM_ROOT/releases"
mv "$PUBLISH_TMP" "$FINAL_RELEASE"

echo
echo "Build and publish completed."
echo "Release directory: $FINAL_RELEASE"
cat "$FINAL_RELEASE/SHA256SUMS.txt"

echo
echo "Previous staging data and release backups were retained."
