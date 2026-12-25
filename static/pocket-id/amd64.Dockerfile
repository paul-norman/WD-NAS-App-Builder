FROM alpine:3.22

# Pocket ID's releases are official static programs; the run-as helper built alongside them is fully static (musl) too,
# and the certificate authorities are Alpine's. Zig (cross-compiles the helper), Python (checks the programs' memory pages)
# and QEMU (runs them) are for the ARM models
RUN apk add --no-cache bash build-base ca-certificates python3 qemu-arm wget zig

# Volume that will point to the whole repository
VOLUME /data

WORKDIR /data
