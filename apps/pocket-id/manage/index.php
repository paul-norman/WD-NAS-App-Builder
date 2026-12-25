<?php
// Pocket ID's management page, shown inside the NAS dashboard (CenterType 1) - for NAS admins only, see
// manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('pocket-id');

header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
?>
<div id="pocket-id-manage">
    <?php manage_styles('pocket-id-manage'); ?>

    <h2>Pocket ID</h2>
    <table>
        <tr><td>Status</td><td data-pocketid="status">…</td></tr>
        <tr><td>Version</td><td data-pocketid="version">-</td></tr>
        <tr><td>Address</td><td data-pocketid="address">-</td></tr>
    </table>
    <p class="mg-bad" data-pocketid="restart-note" hidden></p>
    <p><a class="mg-button" data-pocketid="open" href="#" target="_blank" rel="noopener" hidden>Open Pocket ID</a>
        <button type="button" data-pocketid-action="restart">Restart Pocket ID</button></p>

    <h3>Signing in without a passkey</h3>
    <p><label>User name or email <input type="text" data-pocketid="user" value="admin" spellcheck="false" autocapitalize="off"></label>
        <button type="button" data-pocketid-action="link">Make a sign-in link</button></p>
    <p data-pocketid="link-box" hidden><a data-pocketid="link" href="#" target="_blank" rel="noopener"></a></p>
    <p data-pocketid="link-message"></p>
    <p class="mg-note">For your first visit: the app made an administrator account, <code>admin</code>, so nobody else can
        claim Pocket ID. Open its link, then add a passkey (and your email address) to the account straight away. It's also
        the way back in for anyone who has lost their passkey. A link works once, within an hour: whoever opens it is
        signed in as that user, so only give it to them.</p>
    <p class="mg-note">Decide on Pocket ID's address before adding passkeys: they only work at the address they were made
        at. If its name or the domain is changed in the Nginx app, everyone needs a link from here and a new passkey, and
        the apps that sign in with Pocket ID need its new address.</p>

    <h3>Encryption key</h3>
    <p><code data-pocketid="key">••••••••••••</code>
        <button type="button" data-pocketid-action="show">Show</button> <button type="button" data-pocketid-action="copy">Copy</button></p>
    <p data-pocketid="key-message"></p>
    <p class="mg-note">Keep a copy of this key away from the NAS (e.g. in a password manager): the backups don't contain it,
        and can't be used without it.</p>

    <h3>Backups</h3>
    <p><label>Folder <input type="text" data-pocketid="backup-dir" size="40" spellcheck="false"></label>
        <label>Keep <input type="number" data-pocketid="backup-keep" min="1" max="365" style="width: 5em"> backups</label>
        <button type="button" data-pocketid-action="backup-settings">Save</button></p>
    <p><button type="button" data-pocketid-action="backup">Back up now</button></p>
    <p data-pocketid="backup-message"></p>
    <p class="mg-note">Every day at 02:25: Pocket ID's users, passkeys, apps, settings and pictures, readable by root only.
        See the app's README for restoring one.</p>
    <table data-pocketid="backups"></table>

    <details class="mg-section">
        <summary>Pocket ID's latest warnings</summary>
        <pre data-pocketid="log"></pre>
    </details>

    <p data-pocketid="message"></p>

    <script>
    // Wrapped in a closure: nothing may leak into the dashboard's global scope (e.g. it relies on jQuery's $)
    (function () {
        <?php manage_core_script('pocket-id', 'pocketid'); ?>
        <?php manage_secret_script(); ?>

        let loaded     = false;
        let siteStates = {
            no_nginx:  'The Nginx app isn\'t set up - it serves Pocket ID over HTTPS, which passkeys need',
            no_domain: 'Set a domain in the Nginx app first: Pocket ID is then at https://id.<domain>',
            off:       'Switched off in the Nginx app (turn its Pocket ID entry back on there)'
        };

        /**
         * A size, for showing (e.g. 5.2 MB).
         *
         * @param {number} bytes The size, in bytes
         *
         * @return {string} The size, with its unit
         */
        function formatSize(bytes) {
            return bytes >= 1048576 ? `${(bytes / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;
        }

        /**
         * Shows the backups in their table.
         *
         * @param {Array.<Object>} backups The backups: name, time (seconds) and size
         *
         * @return {void}
         */
        function fillBackups(backups) {
            let table = part('backups');

            table.textContent = '';

            if (!backups.length) {
                table.insertRow().insertCell().textContent = 'No backups yet';

                return;
            }

            backups.forEach(function (backup) {
                let row = table.insertRow();

                row.insertCell().textContent = backup.name;
                row.insertCell().textContent = new Date(backup.time * 1000).toLocaleString();
                row.insertCell().textContent = formatSize(backup.size);
            });
        }

        /**
         * Loads the app's status from its API and shows it.
         *
         * @return {Promise} Done once it's shown
         */
        function refresh() {
            return call('status').then(function (response) {
                if (!response.ok) {
                    say(response.error, false);

                    return;
                }

                let status = part('status');

                status.textContent = !response.running ? 'Stopped' : (response.answering ? 'Running' : 'Starting…');
                status.className   = response.running && response.answering ? 'mg-ok' : 'mg-bad';

                part('version').textContent = response.version || '-';

                let address = part('address');

                address.textContent = response.site.url || siteStates[response.site.state];
                address.className   = response.site.url ? '' : 'mg-bad';

                part('open').hidden              = !response.site.url;
                part('open').href                = response.site.url || '#';
                part('restart-note').hidden      = !response.restart_needed;
                part('restart-note').textContent = response.old_url ?
                    `Its address was ${response.old_url}, where its passkeys were made: they won't work at the new one. Change it back in the Nginx app, or restart Pocket ID to use the new address.` :
                    'Restart Pocket ID to use its new address.';

                // The settings are only filled in once, so a refresh doesn't undo changes being made
                if (!loaded) {
                    part('backup-dir').value       = response.backup_dir;
                    part('backup-dir').placeholder = response.backup_dir_default;
                    part('backup-keep').value      = response.backup_keep;

                    loaded = true;
                }

                fillBackups(response.backups);

                part('log').textContent = response.log.length ? response.log.join('\n') : 'Nothing logged';
            });
        }

        // Keep the page current, until the dashboard removes it
        <?php manage_timer_script(); ?>
        <?php manage_act_script(); ?>

        // The encryption key: Show / Hide and Copy (fetched when first needed)
        secretControls(part('key'), button('show'), button('copy'), function () {
            return call('key', { show: 1 }).then(function (response) {
                if (!response.ok) {
                    say(response.error, false, 'key-message');

                    return null;
                }

                return response.key;
            });
        });

        button('link').addEventListener('click', function () {
            let user = part('user').value.trim();

            part('link-box').hidden = true;

            act('link', { user: user }, 'Making a link…', `This link signs in as ${user}, once, within an hour.`, 'link-message').then(function (response) {
                if (response) {
                    part('link').href        = response.link;
                    part('link').textContent = response.link;
                    part('link-box').hidden  = false;
                }
            });
        });

        button('backup-settings').addEventListener('click', function () {
            act('backup_settings', { dir: part('backup-dir').value, keep: part('backup-keep').value }, 'Saving…', 'Backup settings saved.', 'backup-message');
        });

        button('backup').addEventListener('click', function () {
            act('backup_now', { confirm: 1 }, 'Backing up…', 'Backed up.', 'backup-message');
        });

        button('restart').addEventListener('click', function () {
            act('restart', { confirm: 1 }, 'Restarting Pocket ID…', 'Pocket ID restarted.');
        });

        refresh();
    })();
    </script>
</div>
