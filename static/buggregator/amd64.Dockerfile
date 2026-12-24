# Buggregator's release is an official static program; the login in front of it is built from front/ (Go). QEMU checks
# both on an emulated processor like the NAS's (without AVX)
FROM golang:1.27.3-alpine

RUN apk add --no-cache bash curl qemu-x86_64 wget

# Volume that will point to the whole repository
VOLUME /data

WORKDIR /data
