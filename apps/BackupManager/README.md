# Backup Manager
Incremental backups for WD My Cloud OS5 NAS devices

Intended for WD My Cloud OS5, initially targeting the WD MyCloud EX4100 model (armhf - Marvell Armada).

## Implemented
- Read mounted ext4 destination filesystems from `/proc/mounts` (excluding source volume and descendants): See companion development - [EncDiskManager](https://github.com/EventuallyFixed/EncDiskManager)
- Select a destination disk.
- Discover direct child directories of `/mnt/HD/HD_a2` via symbolic links in `/shares` (excludes `Volume_1`).
- Save per-destination source selections to `<mount>/.backupmanager/config.json` using the filesystem UUID.
- List existing `backup_YYYYMMDD_HHMMSS` snapshots, newest first.
- Show timestamps as local NAS time without UTC conversion.
- Run incremental rsync backups with hard-linked snapshots; require a valid destination configuration.
- Start and stop backups, view snapshot status and inspect backup logs.
- Administrator sign-in over HTTPS, with Change Password and Sign Out controls.
- Per-destination share selection and backup filters.

## Important deployment note
If you choose to install this it is _at your own risk_: **Be sure and have backups of your data before embarking**.

This is a simple PHP based application that manages backups using 'rsync' in a manner similar to Apple's Time Machine, where incremental backups happen after the first complete backup. Unchanged files are hard-linked between snapshots, avoiding duplicate file data; new and changed files require additional space. Configuration and pruning rules are saved on the selected destination disk. Pruning applies to snapshots on that disk. If there is not enough space on the disk the oldest backup is removed and it will try again.

The config directory on the attached disk is created only when saving a configuration, and only on the target disk. Backup and log directories are not created during discovery but on creation of the backup.

For an EX4100 with the standard application path, the setup code is stored at:

```sh
cat /mnt/HD/HD_a2/Nas_Prog/_BackupManager/setup-token
```

Run this in an appropriately privileged SSH session on your NAS. Keep the code private. It is removed after administrator setup.

# Main Features

## List of backups
Selecting a disk attached via USB changes the details beneath
<img width="963" height="679" alt="Backups" src="https://github.com/user-attachments/assets/bff0ed70-0558-44f2-a4db-478fe70bd989" />

## Per-disk Configuration
The application knows it 'owns' the disk by writing a configuration there.
<img width="967" height="707" alt="Configuration" src="https://github.com/user-attachments/assets/ae0e2db9-7a38-43e2-a04f-74765197c5cb" />

## Backup Pruning
A wide range of options to prune the backups on the selected disk
<img width="959" height="786" alt="Pruning" src="https://github.com/user-attachments/assets/a5b35241-90c2-4750-8e10-f56bcfac8e6c" />


## Background operations (v1.1.1)

Backup, manual pruning and snapshot deletion run in detached PHP CLI workers rather than long-running web requests. The interface polls job status and disables conflicting controls while an operation is active. Closing the browser does not stop the worker. A per-filesystem exclusive lock prevents overlapping destination operations.

Stop Backup shows a disabled **Stopping...** button while cancellation is in progress. Finalisation and pruning cannot be cancelled. Interrupted backups retain incomplete data; recovery checks the destination filesystem UUID before clearing stale running state. Do not disconnect or unmount a destination while an operation is active.

The Available Backups table includes a Prune indicator showing which snapshots would be removed using the saved retention rules. Saving Configuration or Pruning keeps the corresponding tab selected.

## Live backup list and deletion (v1.1.2)

The Available Backups table refreshes automatically during background operations, showing new snapshots, status changes, removed snapshots and the updated backup count. Manual snapshot deletion displays **Deleting** while the job is active.

When deleting the snapshot referenced by `backup/current`, Backup Manager atomically redirects the symlink to the newest remaining Complete snapshot before removing backup data. Incomplete and cancelled snapshots are not selected as incremental bases. If no Complete snapshot remains, the symlink is removed. Deleting an older snapshot leaves the current link unchanged.

## Supported build targets (v1.1.2)

| Architecture | Models |
| --- | --- |
| armhf | WDCloud, WDMyCloud, WDMyCloudMirror, WDMyCloudEX4100, WDMyCloudEX2100, MyCloudEX2Ultra |
| amd64 | MyCloudPR4100, MyCloudPR2100, WDMyCloudDL4100, WDMyCloudDL2100 |

Minimum firmware: 5.27.157. Installation, password change, incremental backup and background-operation and v1.1.2 acceptance tests have been performed on the EX4100; other targets have been built but not hardware-tested.

## Building

Use the WD-NAS-App-Builder and a separate sibling `BackupManager_Staging` directory with the `wd_builder:latest` Docker image. Ensure the staging `mksapkg-OS5` utility is executable. Run `./build.sh` as a normal user with sudo access for Docker. The build restores ownership of generated staging files and writes ten model installers and two architecture archives to `releases/<version>/`, printing SHA-256 checksums. Release binaries are distributed as GitHub Release assets rather than committed to Git.

## Changing the administrator password

Select **Change Password** beside **Sign Out**, enter the current password and confirm the new password. After a successful change, sign in again using the new password. The current session is ended; other existing sessions are not explicitly revoked.
