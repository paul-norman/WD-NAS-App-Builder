# Docker App

Installs the Docker engine, Docker Compose and the [Portainer](https://www.portainer.io/) web UI from Docker's static binaries, so containers can be run natively on the NAS without an outdated Docker package.

- `docker`, `dockerd`, `docker-compose` and the other binaries are linked into `/sbin`. Compose is also installed as a Docker CLI plugin, so both `docker compose` *(as most guides write it)* and `docker-compose` work.
- Images, containers and volumes are stored next to the app, e.g. `/mnt/HD/HD_a2/Nas_Prog/_docker` *(linked to `/var/lib/docker`)*, and are kept across reinstalls.
- The WD kernel *(4.14)* has no `overlay` file system, so the app includes an `overlay.ko` kernel module *(plus `iptable_raw.ko`, which Docker 28+ uses to block access to unpublished container ports)*, built from WD's own GPL source by `static/docker`. With it, images are stored efficiently with overlay *(see Image storage below)*.
- A kernel module only fits the exact kernel it was built for, so each model gets its own build, and the modules are **only loaded on the model and firmware versions they were built for** *(see `MODELS`, `VERSION` and `ALSO_FITS` in `static/docker/build.sh`: the modules are built for `VERSION`, and also loaded on each older firmware in `ALSO_FITS`, whose kernel source the build checks is identical)*:

| Model | Modules | Tested on a real NAS |
| ----- | ------- | -------------------- |
| PR4100 | yes | yes |
| PR2100 | yes *(WD's kernel source and config are identical to the PR4100's)* | via the PR4100 |
| DL4100 | yes *(own kernel config)* | no |
| DL2100 | yes *(the DL4100's kernel source and config; from firmware 5.33.103 - WD's earlier GPL archives for it are truncated)* | no |
| ARM models | no | - |

- On any other model or firmware *(e.g. after a firmware update)* images are stored with containerd's `native` storage instead, which works everywhere but makes every image layer a full copy *(much more disk space, slow with large images)*. The log says when this happens; rebuild the app with `VERSION` set to the new firmware *(and `GPL_DATE` to its GPL source date)* to restore `overlayfs`, and add the previous firmware to `ALSO_FITS` if WD left the kernel alone *(the build fails if it didn't)*.
- If loading a module ever crashes the NAS, it isn't tried again: a marker file *(`_docker/.loading-<module>`)* left behind by the crash makes Docker fall back to `native` storage. Delete the marker to try again.
- runc needs the usual cgroup layout *(a tmpfs at `/sys/fs/cgroup`, with a folder for each controller)*, but WD mounts its own `cpu,memory` cgroup straight at `/sys/fs/cgroup`. `daemon.sh` unmounts it and mounts the controllers itself *(not with WD's `cgroupfs-mount`, which some firmware lacks)*. Where WD's mount can't be unmounted *(it's busy on the EX4100)*, Docker gets its own mount namespace *(a slave of the NAS's, so later mounts such as USB drives still reach containers)* and the layout is changed only there: the rest of the NAS keeps WD's mounts, and sees Docker's memory cgroup at `/sys/fs/cgroup/docker`.
- Containers' published ports are forwarded by the firewall, also for connections from the NAS itself *(`"userland-proxy": false` in `daemon.json`)*: Docker's `docker-proxy` helper, which would otherwise handle connections to `127.0.0.1`, accepts them but never passes them on, on WD's NAS - so e.g. the Nginx app couldn't reach Portainer at `127.0.0.1:9000`.
- Containers' logs are capped at 30MB each *(three files of 10MB, in `daemon.json`)* - Docker keeps them on the NAS's disk, and would otherwise let them grow forever. This applies to containers created after the setting: to apply it to an existing one, recreate it *(e.g. `docker rm -f portainer`, then restart the Docker app, which creates Portainer again - its settings are kept in the `portainer_data` volume)*.
- Docker and all its containers share a limited part of the NAS's memory: half by default *(a third on devices with 1GB or less)*, adjustable on the management page from 25% to 90% *(e.g. after a memory upgrade)*. The rest is left for the NAS itself and its other apps.
- Portainer is created on first start and is available on port `9000` *(HTTP)* and `9443` *(HTTPS)*. The page's Open Portainer button uses `9443` *(the browser warns about Portainer's own certificate the first time)*, or the Nginx app's address when it serves Portainer; `9000` stays for the Nginx app, which proxies to it on the NAS itself.

## Image storage

Images are stored by **containerd** *(Docker's image store since Docker 29; `"containerd-snapshotter": true` in `daemon.json`)*, laid out with `overlayfs` when the overlay module is loaded, otherwise `native`:

- WD's ext4 can't store `security.*` file attributes *(its kernel is built without them)*. Docker's older image store *(`overlay2` / `vfs`)* fails to pull any image with a file capability *(e.g. `jlesage/*`: `lsetxattr ... security.capability: operation not supported`)*; containerd skips the attribute and pulls it. Such a program loses its capability, which rarely matters: Docker already lets containers bind ports below 1024, and most run as root.
- containerd also keeps each image's compressed download next to its unpacked files, so images take roughly 30-50% more disk space than with the older store.
- Earlier versions of the app used the older store. Its images and containers stay on disk but are no longer used *(the page and the log say so)*: pull or create them again *(e.g. reinstall recipes from the Store; volumes and bind-mounted folders are kept, so Portainer keeps its settings)*, then delete `_docker/overlay2` and `_docker/image/overlay2` *(or `vfs`)* to free their space.

## ARM models

WD's ARM models run their kernel with 32KB memory pages *(Intel models: 4KB)*. A program can only be loaded there if its file is laid out for pages that large *(64KB-aligned)*, and most current `linux/arm/v7` images are built for 4KB pages: their programs crash at once *(exit code 139, a segmentation fault)*, before doing anything. Docker itself, Portainer and the app's own ARM builds are fine; it's the images that decide. This was reported on an EX4100:

| Base image *(arm/v7)* | 32KB pages |
| --------------------- | ---------- |
| Alpine 3.17 | works |
| Alpine 3.18 and later | crash *(exit 139)* |
| Debian Bullseye, Ubuntu 22.04 | work *(reported for QNAP's ARM models, which have the same page size)* |
| Debian Bookworm and later, Ubuntu 24.04 | crash *(the same report)* |

So an image built on an older base may work where the current one doesn't. Older bases no longer get security updates, though. The other way round is rebuilding an image on a base that works, keeping its application: [qnap-32k-containers](https://github.com/laroy-sh/qnap-32k-containers) does this for some images *(e.g. Pi-hole, Syncthing)* on QNAP's 32KB-page models. That's untested on WD's. The Store's recipes are for Intel models only.

## Management page

Docker's page in the NAS dashboard *(Apps → Docker)* shows:

- whether Docker is running, its version and image storage, and whether the kernel modules loaded *(and if not, why: another model or firmware, or a crash marker)*
- Docker's memory limit, what its containers use and the NAS's free memory, with a choice of how much of the NAS's memory Docker may use *(applied straight away; a lower limit than the containers already use takes effect when Docker next restarts)*
- Portainer's status, with a link to it, a restart button and, until its admin account is created, the setup token
- the containers and the disk space used by images, containers, volumes and the build cache

It can restart Docker *(every container stops, and only those set to restart automatically start again)* and, after a crash marker stopped the modules from loading, retry loading them. Only NAS admins can use the page *(see [Management pages](../README.md#management-pages))*.

## Portainer

Portainer has full control of Docker, and through it the NAS itself, so give it a strong admin password. The setup page asks for a **setup token**, which Docker's management page shows. Portainer prints it to its log when it starts, so it can also be found over SSH:

```sh
docker logs portainer 2>&1 | grep -i token
```

Setup must be completed within a few minutes of Portainer starting; if the page says it has timed out, restart Portainer *(from the management page, or `docker restart portainer`)*, which also prints a new token, and try again.

Portainer is only created if no container named `portainer` exists, so upgrading the app doesn't upgrade an existing Portainer. To upgrade it, remove the container *(its settings are kept in the `portainer_data` volume)*, then disable and re-enable the app:

```sh
docker rm -f portainer
```

## Troubleshooting

- App script log: `/tmp/debug_apkg`
- Docker daemon log: `/mnt/HD/HD_a2/Nas_Prog/_docker/docker.log` *(adjust the volume to match your install)*

The daemon can also be controlled directly over SSH with `daemon.sh` in the app's install directory, e.g. `/mnt/HD/HD_a2/Nas_Prog/docker/daemon.sh status`. It accepts `setup`, `start`, `stop`, `shutdown` *(stop and unmount everything)*, `status`, `issetup` and `memory` *(apply the memory limit without restarting Docker)*.

## Building the Docker app

From the project root directory:

```bash
./build.sh docker
```

The WD bin files will be created in `packages/docker/`. The Docker Compose version is set in `build.sh` and the Portainer version in `start.sh`.

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
