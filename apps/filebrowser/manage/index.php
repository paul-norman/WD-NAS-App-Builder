<?php
// FileBrowser Quantum's management page, shown inside the NAS dashboard (CenterType 1) - for NAS admins only, see
// manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('filebrowser');

header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
?>
<div id="filebrowser-manage">
    <?php manage_styles('filebrowser-manage'); ?>
    <style>
        #filebrowser-manage [data-fb="editor"] { border: 1px solid #ddd; padding: 0.5rem 1rem; margin: 0.5rem 0; }
    </style>

    <h2>FileBrowser Quantum</h2>
    <table>
        <tr><td>Status</td><td data-fb="status">…</td></tr>
        <tr><td>Version</td><td data-fb="version">-</td></tr>
        <tr><td>Address</td><td data-fb="address">-</td></tr>
    </table>
    <p><a class="mg-button" data-fb="link" href="#" target="_blank" rel="noopener">Open FileBrowser Quantum</a>
        <button type="button" data-fb-action="restart">Restart FileBrowser Quantum</button></p>

    <h3>Logging in</h3>
    <p data-fb="admin-box">User name <code>admin</code>, password <code data-fb="password">••••••••••••</code>
        <button type="button" data-fb-action="show">Show</button> <button type="button" data-fb-action="copy">Copy</button></p>
    <p data-fb="admin-waiting" hidden>The admin account is made when FileBrowser Quantum first starts.</p>
    <p><input type="password" data-fb="new" placeholder="New password (leave empty to generate one)" autocomplete="new-password">
        <button type="button" data-show-for="new">Show</button>
        <button type="button" data-fb-action="new-password">Change password</button></p>
    <p data-fb="password-message"></p>
    <p class="mg-note">The app made this account, so nobody else can claim FileBrowser Quantum. Add everyone else's
        accounts in its own settings (Settings → User Management): who sees which folder, and what they may do there, is
        set there too - new accounts can only view and download until you allow more. Nobody can sign themselves up. If you
        change admin's password in FileBrowser Quantum, this page no longer knows it: Change password sets a new one (and
        turns off its two-factor login).</p>

    <h3>Folders</h3>
    <table data-fb="folders"></table>
    <p><button type="button" data-fb-action="add-folder">Add a folder</button></p>
    <div data-fb="editor" hidden>
        <p><label>Folder <input type="text" data-fb="path" spellcheck="false" size="40" placeholder="/mnt/HD/HD_a2/Public"></label></p>
        <p><label>Its name <input type="text" data-fb="name" spellcheck="false" placeholder="Public"></label></p>
        <p><button type="button" data-fb-action="save-folder">Save</button>
            <button type="button" data-fb-action="cancel-folder">Cancel</button></p>
        <p class="mg-note">The name is what FileBrowser Quantum shows (and puts in its addresses). Accounts made from now
            on are given every folder; give a new folder to the accounts already there (admin included) in FileBrowser
            Quantum's User Management.</p>
    </div>
    <p data-fb="folders-message"></p>
    <p class="mg-note">FileBrowser Quantum runs as its own user, in the NAS's share group: it can use any share (they're
        open to that group), and what it adds can be changed over SMB too. It keeps an index of each folder for its search
        (with its database and thumbnails, in <code>Nas_Prog/_filebrowser</code>), and looks for changes from time to time:
        every hour or more for a small folder, so the disks may sleep less. FileBrowser Quantum restarts.</p>

    <h3>Settings</h3>
    <p><label><input type="checkbox" data-fb="local"> Only through the Nginx app (HTTPS)</label>
        <button type="button" data-fb-action="settings">Save</button></p>
    <p class="mg-note">Otherwise it's also reachable on port 8110 from the local network, over plain HTTP. It has WebDAV
        too, at <code>/dav/&lt;folder name&gt;/</code> on the same address (see FileBrowser Quantum's documentation for
        logging in to it). FileBrowser Quantum restarts.</p>

    <details class="mg-section">
        <summary>FileBrowser Quantum's latest log lines</summary>
        <pre data-fb="log"></pre>
    </details>

    <p data-fb="message"></p>

    <script>
    // Wrapped in a closure: nothing may leak into the dashboard's global scope (e.g. it relies on jQuery's $)
    (function () {
        <?php manage_core_script('filebrowser', 'fb'); ?>
        <?php manage_secret_script(); ?>

        let editing    = '';
        let loaded     = false;
        let siteStates = {
            no_nginx:  'the Nginx app isn\'t set up',
            no_domain: 'set a domain in the Nginx app',
            off:       'switched off in the Nginx app'
        };

        /**
         * Makes an element, with its text (set as text) and class.
         *
         * @param {string} tag       Its tag
         * @param {string} text      Its text ('' for none)
         * @param {string} className Its class names ('' for none)
         *
         * @return {HTMLElement} The element
         */
        function element(tag, text, className) {
            let node = document.createElement(tag);

            if (text) {
                node.textContent = text;
            }

            if (className) {
                node.className = className;
            }

            return node;
        }

        /**
         * Opens the folder editor.
         *
         * @param {Object|null} folder The folder to change (name and path), or null for a new one
         *
         * @return {void}
         */
        function openEditor(folder) {
            editing = folder ? folder.name : '';

            part('path').value    = folder ? folder.path : '';
            part('name').value    = folder ? folder.name : '';
            part('editor').hidden = false;
        }

        /**
         * Shows the folders: each one's name and folder, and whether FileBrowser can write there - with Change and Remove.
         *
         * @param {Array.<Object>} folders The folders: name, path and can
         *
         * @return {void}
         */
        function fillFolders(folders) {
            let table = part('folders');

            table.textContent = '';

            if (!folders.length) {
                table.insertRow().insertCell().textContent = 'No folders yet: FileBrowser Quantum shows an empty one';

                return;
            }

            folders.forEach(function (folder) {
                let row = table.insertRow();

                row.insertCell().appendChild(element('strong', folder.name, ''));

                let cell = row.insertCell();

                cell.appendChild(element('div', folder.path, ''));

                if (folder.can !== 'write') {
                    cell.appendChild(element('div', folder.can === 'missing' ? 'This folder no longer exists'
                        : (folder.can === 'read' ? 'FileBrowser Quantum can only read this folder: changes to it will fail'
                            : 'FileBrowser Quantum can\'t open this folder'), 'mg-bad'));
                }

                let actions = row.insertCell();
                let edit    = element('button', 'Change', '');
                let remove  = element('button', 'Remove', '');

                edit.type = remove.type = 'button';

                actions.appendChild(edit);
                actions.appendChild(document.createTextNode(' '));
                actions.appendChild(remove);

                edit.addEventListener('click', function () {
                    openEditor(folder);
                });

                remove.addEventListener('click', function () {
                    if (!window.confirm(`Stop offering ${folder.path} in FileBrowser Quantum? Its files stay where they are.`)) {
                        return;
                    }

                    act('remove_folder', { name: folder.name }, 'Updating…', `${folder.name} removed - FileBrowser Quantum restarted.`, 'folders-message');
                });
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

                // Its addresses: the Nginx app's (HTTPS), and port 8110 on the local network unless only through the
                // Nginx app
                let addresses = [];

                if (response.site.url) {
                    addresses.push(response.site.url);
                }

                if (response.listen === 'all') {
                    addresses.push(`http://${window.location.hostname}:8110/`);
                }

                let none  = 'none - turn off "Only through the Nginx app", or set the Nginx app up';
                let https = response.site.url ? '' : ` (HTTPS: ${siteStates[response.site.state]})`;

                part('address').textContent = `${addresses.join(' and ') || none}${https}`;
                part('address').className   = addresses.length ? '' : 'mg-bad';
                part('link').hidden         = !addresses.length;
                part('link').href           = addresses[0] || '#';

                part('admin-box').hidden     = !response.admin;
                part('admin-waiting').hidden = response.admin;

                if (!loaded) {
                    part('local').checked = response.listen === 'local';

                    loaded = true;
                }

                fillFolders(response.folders);

                part('log').textContent = response.log.length ? response.log.join('\n') : 'Nothing logged';
            });
        }

        // Keep the page current, until the dashboard removes it
        <?php manage_timer_script(); ?>
        <?php manage_act_script(); ?>

        // The admin password: Show / Hide and Copy (fetched when first needed)
        let password = secretControls(part('password'), button('show'), button('copy'), function () {
            return call('password', { show: 1 }).then(function (response) {
                if (!response.ok) {
                    say(response.error, false, 'password-message');

                    return null;
                }

                return response.password;
            });
        });

        button('new-password').addEventListener('click', function () {
            if (!window.confirm('Set a new password for FileBrowser Quantum\'s admin account? FileBrowser Quantum restarts.')) {
                return;
            }

            act('new_password', { confirm: 1, password: part('new').value.trim() }, 'Setting a new password…', 'New password in use.', 'password-message').then(function (response) {
                if (response) {
                    part('new').value = '';

                    password.set(response.password);
                }
            });
        });

        button('add-folder').addEventListener('click', function () {
            openEditor(null);
        });

        button('cancel-folder').addEventListener('click', function () {
            part('editor').hidden = true;
        });

        button('save-folder').addEventListener('click', function () {
            let name = part('name').value.trim();

            act('save_folder', { old_name: editing, name: name, path: part('path').value.trim() }, 'Saving…', `${name} saved - FileBrowser Quantum restarted.`, 'folders-message').then(function (response) {
                if (response) {
                    part('editor').hidden = true;
                }
            });
        });

        button('restart').addEventListener('click', function () {
            act('restart', { confirm: 1 }, 'Restarting FileBrowser Quantum…', 'FileBrowser Quantum restarted.');
        });

        button('settings').addEventListener('click', function () {
            let local = part('local').checked;

            act('settings', { listen: local ? 'local' : 'all' }, 'Saving…', local ?
                'FileBrowser Quantum is now only reachable through the Nginx app.' : 'FileBrowser Quantum is reachable on port 8110 too.');
        });

        refresh();
    })();
    </script>
</div>
