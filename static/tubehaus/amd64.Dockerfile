FROM debian:bullseye

ENV LANG=C.UTF-8

# Bullseye (the NAS's Debian version) is end of life, so its packages are only on the archive mirror
RUN printf 'deb http://archive.debian.org/debian bullseye main\ndeb http://archive.debian.org/debian-security bullseye-security main\n' > /etc/apt/sources.list && \
	rm -f /etc/apt/sources.list.d/*

# TubeHaus's packages (yt-dlp, its EJS solver, Deno) come as wheels into a portable Python; ffmpeg (stream copy only)
# and the run-as helper are compiled here, statically
RUN apt-get update && \
	DEBIAN_FRONTEND=noninteractive apt-get install -yy --no-install-recommends \
	binutils \
	ca-certificates \
	curl \
	gcc \
	libc6-dev \
	make \
	pkg-config \
	wget \
	xz-utils \
	zlib1g-dev && \
	rm -rf /var/lib/apt/lists/*

# Volume that will point to the whole repository
VOLUME /data

WORKDIR /data
