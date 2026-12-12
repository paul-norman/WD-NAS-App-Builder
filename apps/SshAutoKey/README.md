# Ssh Auto-Key

Restore root SSH keys automatically after WD My Cloud OS5 startup, and on demand.

## Features

- HTTPS administrator interface for uploading, replacing and deleting SSH archives.
- Manual restoration and automatic restoration after WD startup readiness.
- Validated gzip-compressed TAR archives restricted to /home/root/.ssh.
- Root-owned private storage; restored directories use mode 700 and files mode 600.
- Existing files not included in the archive are preserved.
- No modifications to WD startup scripts or additional software dependencies.

## Screenshot
<img width="530" height="783" alt="SSH Auto Key Screenshot" src="https://github.com/user-attachments/assets/261fb922-29fa-4184-bd02-14dbc480ce17" />

## Installation

Install the model-specific .bin package through the WD Dashboard, enable the app and select Configure. Retrieve the initial administrator setup code over SSH from the application's private data directory (on EX4100: /mnt/HD/HD_a2/Nas_Prog/_SshAutoKey/setup-token). Set an administrator password.

## Changing the administrator password

Select Change Password beside Sign out. Enter the current password, a new password of at least 12 characters, and confirmation. Other existing authenticated sessions are not automatically revoked.

## Usage

Upload a tar.gz archive to the NAS. It should as a minimum contain

```
.ssh
 \authorized_keys
```

Upload it through the application. Uploading does not immediately restore files. Select Restore now and/or leave the app enabled for automatic restoration after reboot.

Archives must contain only regular files and directories under .ssh, with no symbolic or hard links or special files. Limits: 512 kiB compressed, 2 MiB Gzip decompressed Tar, 1024 entries. The stored archive is not encrypted; protect copies containing private keys.

Deleting the archive does not delete restored SSH files. Restoration replaces included files individually, not as a single atomic directory transaction.

## Compatibility

WD My Cloud OS5, minimum firmware 5.27.157. Tested on WDMyCloudEX4100 with PHP 7.4 and BusyBox 1.30.1. Other model packages are build targets, not hardware-validated.

## Startup

The standard app start.sh launches a background worker and returns immediately. The worker waits for WD boot and module readiness, restores the archive once per boot on success, and exits.

## Validation

48 Docker checks passed during development. EX4100 installation, upgrade, authentication, upload, overwrite, deletion, manual restoration and automatic restoration after reboot were tested, including genuine SSH keys, on v0.1.1. Version 1.0.0 promotes that implementation without functional changes.
