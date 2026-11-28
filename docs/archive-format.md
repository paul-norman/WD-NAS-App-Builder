# SSH archive format

Create an archive locally on the NAS using a private temporary directory:

```sh
umask 077
work=$(mktemp -d) || exit 1
tar -czf "$work/ssh-keys.tar.gz" -C /home/root .ssh
```

Transfer securely and remove the temporary copy when finished. Never commit an archive or SSH keys to GitHub.

## Validation requirements

- Accept gzip-compressed tar containing only regular files and directories under `.ssh`.
- Reject absolute paths, parent traversal, links, special files, duplicate file paths and unsupported tar extensions.
- Validate the entire archive before changing the destination.
- Bound decompressed size and check available storage.
- Reject destination symlinks and non-regular file conflicts; replace files atomically rather than writing through existing hard links.
- Set root ownership, directory mode 0700 and file mode 0600.
- Preserve existing files not included in the archive.
- Serialize manual and automatic restoration.
- Never restart SSH or change WD-managed startup scripts.

Implementation and tests are pending. Do not use raw tar extraction on uploaded archives.

## Upload and replacement

Accept arbitrary filenames ending in .tar.gz or .tgz. Verify actual gzip format and validate TAR contents, not just the extension or browser MIME type. The compressed limit is 512 KiB and the decompressed TAR limit is 2 MiB. Store internally as ssh-keys.tar.gz. If an archive exists, require one explicit overwrite confirmation, enforced server-side. Preserve the existing archive on cancellation or validation failure; replace atomically under the shared restoration lock. Uploading does not itself restore SSH files.
