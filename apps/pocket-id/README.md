# Pocket ID App

[Pocket ID](https://pocket-id.org) lets people sign in to your own apps with passkeys *(a fingerprint, a face, a phone or a security key)* instead of a password for each. It's a simple OpenID Connect *(OIDC)* provider: apps that support OIDC send people to it to sign in. It runs natively on the NAS *(no Docker)*.

- **Needs the [Nginx app](../nginx/README.md)** *(`InstDepend` in `apkg.rc`, so the NAS won't install it without)*: passkeys only work over HTTPS. Pocket ID listens on the NAS itself only *(`127.0.0.1:1411`)*, and the Nginx app serves it at `https://id.<its domain>` - the site is added automatically.
- **Decide on its address before adding passkeys**: they only work at the address they were made at. If the site's name or the domain is changed later in the Nginx app, everyone needs a sign-in link and a new passkey, and the apps that use Pocket ID need its new address.
- It runs as its own `pocketid` user *(created by the app, ID 495)*, not as root. In a quick check on a PC it used about 80MB of memory.
- Its anonymous daily usage report and its own update check are switched off: updates come with new versions of the app, and the NAS shows an alert when a new release is out *(checked weekly)*.
- **The ARM models**: the same Pocket ID, from its official ARM release. Its package is checked under emulation, not yet tried on an ARM NAS.
- Its data is kept next to the app, e.g. `/mnt/HD/HD_a2/Nas_Prog/_pocket-id`, and survives reinstalls and removal:
  - `data/` - its SQLite databases and uploaded pictures, readable only by its user
  - `encryption_key` - the key that protects its signing keys and saved passwords *(root only)*
  - `backups/` - the daily backups *(unless another folder is chosen)*
  - `settings`, `pocket-id.env` - the page's settings, and what Pocket ID is started with
  - `cache/`, `tmp/`, `pocket-id.log` - files it can make again, its temporary files, and its warnings and errors *(kept under 1MB)*

## Getting started

1. In the Nginx app, set the domain up *(with a certificate your devices trust)*. If you'd like another name than `id`, change it now.
2. On Pocket ID's page *(Apps → Pocket ID)*, choose **Make a sign-in link** for `admin`, and open it.
3. In Pocket ID, add a passkey to the account and fill in its email address. Add a second passkey too, on another device.
4. Copy the **encryption key** from the page to somewhere other than the NAS.
5. Add people in Pocket ID's Administration pages.

The app makes the `admin` account itself. Until there's an account, Pocket ID would let whoever opens it first become its administrator, so the app does this before the Nginx app can pass any visitor on to it. Nobody can sign themselves up unless you allow it in Pocket ID's settings.

## Signing in to other apps with it

In Pocket ID's Administration pages, add the app as an OIDC client. Then put Pocket ID's address, the client ID and its secret in the app's own settings. Pocket ID's [documentation](https://pocket-id.org/docs) covers many apps. Of the ones here, Immich, Forgejo and Audiobookshelf have these settings in their own administration pages.

Keep another way in *(e.g. the app's own admin password)*, in case Pocket ID isn't available. The app's server connects to Pocket ID as well, so the NAS - and any Docker container - must be able to find `id.<domain>` and trust its certificate: a certificate from Let's Encrypt works, a self-signed one usually doesn't.

## Management page

It shows whether Pocket ID is running, its version and address, and its latest warnings; makes sign-in links; shows the encryption key; sets where backups go and how many are kept, and makes one; and restarts it. Only NAS admins can use the page *(see [Management pages](../README.md#management-pages))*.

A sign-in link works once, within an hour, for any account - it's the way back in for someone who has lost their passkey.

## Backups

Every day at 02:25, and with **Back up now**: a ZIP of its users, passkeys, apps, settings and pictures, made with Pocket ID's own export while it runs. By default the newest 14 are kept. They're readable by root only, and aren't encrypted as a whole. They **don't contain the encryption key**, and can't be used without it. Copy both somewhere other than the NAS.

To restore one over SSH *(the app's folder may be on another volume; what's there is backed up first)*:

```sh
sh /mnt/HD/HD_a2/Nas_Prog/pocket-id/pocketid_ctl.sh restore /mnt/HD/HD_a2/Nas_Prog/_pocket-id/backups/pocket-id-<date>-<time>.zip
```

### Moving from Pocket ID in Docker

This needs Pocket ID 3 in Docker, no newer than the app's, and the site here must have the same address as before for the passkeys to keep working.

1. Export its data, then stop its container:

   ```sh
   docker exec <container> /app/pocket-id export --path - > /mnt/HD/HD_a2/pocket-id-export.zip
   ```

2. Install this app, and replace its encryption key with the old one *(the container's `ENCRYPTION_KEY`)*, then restore the export:

   ```sh
   sh /mnt/HD/HD_a2/Nas_Prog/pocket-id/pocketid_ctl.sh stop
   mv /mnt/HD/HD_a2/Nas_Prog/_pocket-id/data /mnt/HD/HD_a2/Nas_Prog/_pocket-id/data.old
   printf '%s' '<the old key>' > /mnt/HD/HD_a2/Nas_Prog/_pocket-id/encryption_key
   sh /mnt/HD/HD_a2/Nas_Prog/pocket-id/pocketid_ctl.sh restore /mnt/HD/HD_a2/pocket-id-export.zip
   ```

3. Once it works, delete the export and `data.old`.

## Building the Pocket ID app

From the project root directory:

```bash
./build.sh pocket-id
```

This first runs `static/pocket-id` *(once per version)*, which downloads Pocket ID's official releases for the Intel and ARM models *(checked against the SHA256s pinned there)* and builds `pocketid_runas`, which runs it as its own user. The WD bin files will be created in `packages/pocket-id/`. To update, change the version in `apkg.rc` and `static/pocket-id/build.sh` *(with the new releases' SHA256s)*. Tests: [`tests/pocket-id`](../../tests/pocket-id/test_app.sh).

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
