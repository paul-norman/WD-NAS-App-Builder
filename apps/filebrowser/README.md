# FileBrowser Quantum App

[FileBrowser Quantum](https://github.com/gtsteffaniak/filebrowser) is a modern file manager for the NAS's shares in a web browser: browse, upload *(large files in resumable chunks)*, download, move, rename and edit files; a fast indexed search; previews of photos *(and on the Intel models, PDFs and documents)*; share links *(with passwords, expiry dates and download limits)*; and users with their own folders, permissions, groups and two-factor login. It runs natively on the NAS *(no Docker)*.

It does much the same job as the [copyparty app](../copyparty/README.md), in a different way: FileBrowser Quantum looks and works like a cloud drive, with its users, access rules and shares managed in its own settings; copyparty is lighter, with its users and folders managed on the app's page.

- It's at `https://filebrowser.<domain>` through the [Nginx app](../nginx/README.md), if installed *(added automatically, with no upload size limit)* - and only there by default. Without the Nginx app *(or with that setting off, on the page)* it's also at `http://<nas-ip>:8110` on the local network, over plain HTTP.
- **Logging in**: the app makes FileBrowser Quantum's `admin` account at its first start, with a password shown on the management page *(nobody else can claim it first)*. Everyone else's accounts are added in FileBrowser Quantum's own settings *(Settings → User Management)*, where it's also set who sees which folder and what they may do there: new accounts can view and download until they're allowed more. Nobody can sign themselves up.
- **Folders** are chosen on the management page: any folder on the NAS's volumes *(or a USB drive)*, each with the name FileBrowser Quantum shows. By default, the `Public` share. `Nas_Prog` *(the apps' own files, with their passwords)* and the volumes' system folders can't be offered. Accounts made after a folder is added are given it; accounts already there *(admin included)* are given it in FileBrowser Quantum's User Management.
- **On the NAS**, it runs as its own `filebrowser` user *(created by the app, ID 497)* in the NAS's `share` group. WD's shares are open to that group, so it can use any of them, and what it creates is writable by the group *(files 664, folders 775)* - so it can be changed over SMB too, as files copied over SMB can be changed in FileBrowser Quantum.
- **Search** uses an index of each folder, kept up to date by looking for changes from time to time *(every hour or more for a small folder, less often for a large one)* - so the disks may sleep less than without it.
- **Not included**: video thumbnails *(they need ffmpeg)* and the OnlyOffice integration *(it needs an OnlyOffice server)*. The program's own update check is off: updates come with new versions of the app, and the NAS shows an alert when a new stable release is out, checked weekly *(its beta releases are left out)*.
- **The ARM models**: the same FileBrowser Quantum, from its official ARM release - without PDF and document previews, which its makers only build for 64-bit processors. Its releases are packed with UPX, which doesn't run on the ARM models' kernels *(their memory pages are larger)*, so the app ships them unpacked *(on the Intel models too: an unpacked program needs less memory)*. Checked under emulation, not yet tried on an ARM NAS.
- Its data is kept next to the app, e.g. `/mnt/HD/HD_a2/Nas_Prog/_filebrowser`, and survives reinstalls and removal: `settings.json` *(where it listens, the folders - root only)*, `admin_password` *(root only)*, `config/config.yaml` *(FileBrowser Quantum's configuration, written from the settings at every start)*, `data/` *(its database with its accounts and shares, its search index and thumbnails - nothing is written into the shares themselves)*, and `filebrowser.log` *(kept under 5MB)*. The files in the shares stay where they are.

## Management page

FileBrowser Quantum's page in the NAS dashboard *(Apps → FileBrowser Quantum)* shows whether it's running, its version and addresses; shows, copies or replaces the admin account's password *(a new one also turns off its two-factor login - the way back in if it's lost)*; adds, renames and removes folders *(checking that they're on the NAS's volumes and that FileBrowser Quantum can write to them)*; limits access to the Nginx app; restarts it; and shows its log. Only NAS admins can use the page *(see [Management pages](../README.md#management-pages))*.

## Building the FileBrowser Quantum app

From the project root directory:

```bash
./build.sh filebrowser
```

This first runs `static/filebrowser` *(once per version)*, which downloads FileBrowser Quantum's official releases for the Intel and ARM models *(checked against the SHA256s pinned there)*, unpacks them, and builds `fb_runas`, which runs it as its own user. The WD bin files will be created in `packages/filebrowser/`. To update, change the version in `apkg.rc` and `static/filebrowser/build.sh` *(with the new releases' SHA256s)*, and check the go-fitz / MuPDF versions its Intel release links in *(listed in [`ci/sources/filebrowser.conf`](../../ci/sources/filebrowser.conf))*. Tests: [`tests/filebrowser`](../../tests/filebrowser/test_app.sh).

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
