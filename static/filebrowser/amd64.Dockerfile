FROM alpine:3.22

# FileBrowser Quantum's releases are official static programs, packed with UPX (unpacked here); the run-as helper built
# alongside them is fully static (musl) too. Zig (cross-compiles the helper), ARM binutils (strip) and QEMU (checks the
# programs) are for the ARM models
RUN apk add --no-cache bash binutils binutils-arm-none-eabi build-base qemu-arm upx wget zig

# Volume that will point to the whole repository
VOLUME /data

WORKDIR /data
