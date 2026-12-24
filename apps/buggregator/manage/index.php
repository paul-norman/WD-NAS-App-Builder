<?php
// Buggregator's management page, shown inside the NAS dashboard (CenterType 1) - for NAS admins only, see
// manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('buggregator');

header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
?>
<div id="buggregator-manage">
    <?php manage_styles('buggregator-manage'); ?>

    <h2>Buggregator</h2>
    <table>
        <tr><td>Status</td><td data-bg="status">…</td></tr>
        <tr><td>Version</td><td data-bg="version">-</td></tr>
        <tr><td>Address</td><td data-bg="address">-</td></tr>
    </table>
    <p><a class="mg-button" data-bg="link" href="#" target="_blank" rel="noopener">Open Buggregator</a>
        <button type="button" data-bg-action="test">Send a test SMS</button>
        <button type="button" data-bg-action="restart">Restart Buggregator</button></p>
    <p data-bg="message"></p>

    <h3>Logging in</h3>
    <p>User name <code>admin</code>, password <code data-bg="password">••••••••••••</code>
        <button type="button" data-bg-action="show">Show</button> <button type="button" data-bg-action="copy">Copy</button></p>
    <p><input type="password" data-bg="new" placeholder="New password (leave empty to generate one)" autocomplete="new-password">
        <button type="button" data-show-for="new">Show</button>
        <button type="button" data-bg-action="set">Change password</button></p>
    <p data-bg="password-message"></p>
    <p class="mg-note">For its interface and its API (the tests that read what it caught give it too). Programs send to
        Buggregator without it, so anyone who can reach these addresses can add events, but not see them.</p>

    <h3>Where your programs send</h3>
    <table>
        <tr><td>SMS, as Twilio</td><td><code data-bg="twilio">-</code> in place of <code>https://api.twilio.com</code> (any account and token)</td></tr>
        <tr><td>SMS, others</td><td><code data-bg="sms">-</code> - or <code>/sms/vonage</code>, <code>/sms/plivo</code>...</td></tr>
        <tr><td>Email (SMTP)</td><td><code data-bg="smtp">-</code> (no encryption, any user name and password)</td></tr>
        <tr><td>Sentry</td><td><code data-bg="sentry">-</code></td></tr>
        <tr><td>Any request</td><td><code data-bg="dump">-</code></td></tr>
        <tr><td>Symfony VarDumper</td><td><code data-bg="dumper">-</code></td></tr>
        <tr><td>Monolog</td><td><code data-bg="monolog">-</code></td></tr>
    </table>
    <p class="mg-note">Nothing is delivered: Buggregator only shows it. Its own interface has instructions for each kind.</p>

    <h3>Settings</h3>
    <p><label><input type="checkbox" data-bg="local"> Only on the NAS itself, and through the Nginx app (HTTPS)</label></p>
    <p class="mg-note">Email, VarDumper and Monolog then only work for programs on the NAS: they don't go through Nginx.</p>
    <p><label>Keep events for <input type="number" data-bg="days" min="0" max="9999"> days (0: until there's no room)</label></p>
    <p><label>Its data can use up to <input type="number" data-bg="size" min="50" max="999999"> MB (then the oldest events go)</label></p>
    <p><label><input type="checkbox" data-bg="requests"> Buggregator may send requests to the NAS and the local network</label></p>
    <p class="mg-note">For sending a captured request again to a program on your network, and mock answers that come from
        one. Off, it only reaches the internet: the NAS has services that trust whatever comes from the NAS itself.</p>
    <p><button type="button" data-bg-action="settings">Save</button></p>
    <p data-bg="settings-message"></p>

    <details class="mg-section">
        <summary>Buggregator's latest log lines</summary>
        <pre data-bg="log"></pre>
    </details>

    <script>
    // Wrapped in a closure: nothing may leak into the dashboard's global scope (e.g. it relies on jQuery's $)
    (function () {
        <?php manage_core_script('buggregator', 'bg'); ?>
        <?php manage_secret_script(); ?>

        let loaded     = false;
        let siteStates = {
            no_nginx:  'the Nginx app isn\'t set up',
            no_domain: 'set a domain in the Nginx app',
            off:       'switched off in the Nginx app'
        };

        /**
         * Shows the addresses programs send to: over HTTP the NAS's port, or the Nginx app's site when that's the only
         * way in.
         *
         * @param {Object} response The app's status
         *
         * @return {void}
         */
        function fillAddresses(response) {
            let local = response.listen === 'local';
            let host  = local ? '127.0.0.1' : window.location.hostname;
            let base  = local && response.site.url ? response.site.url.replace(/\/$/, '') : `http://${host}:8111`;

            part('twilio').textContent  = base;
            part('sms').textContent     = `${base}/sms`;
            part('smtp').textContent    = `${host}:1027`;
            part('sentry').textContent  = `${base.replace('://', '://sentry@')}/1`;
            part('dump').textContent    = base.replace('://', '://http-dump@');
            part('dumper').textContent  = `${host}:9912`;
            part('monolog').textContent = `${host}:9913`;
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

                let addresses = [];

                if (response.site.url) {
                    addresses.push(response.site.url);
                }

                if (response.listen === 'all') {
                    addresses.push(`http://${window.location.hostname}:8111/`);
                }

                let none  = 'none - turn off "Only on the NAS itself", or set the Nginx app up';
                let https = response.site.url ? '' : ` (HTTPS: ${siteStates[response.site.state]})`;

                part('address').textContent = `${addresses.join(' and ') || none}${https}`;
                part('address').className   = addresses.length ? '' : 'mg-bad';
                part('link').hidden         = !addresses.length;
                part('link').href           = addresses[0] || '#';

                fillAddresses(response);

                if (!loaded) {
                    part('local').checked    = response.listen === 'local';
                    part('days').value       = response.keep_days;
                    part('size').value       = response.max_mb;
                    part('requests').checked = response.local_requests;

                    loaded = true;
                }

                part('log').textContent = response.log.length ? response.log.join('\n') : 'Nothing logged';
            });
        }

        // Keep the page current, until the dashboard removes it
        <?php manage_timer_script(); ?>
        <?php manage_act_script(); ?>

        button('test').addEventListener('click', function () {
            act('test_sms', { confirm: 1 }, 'Sending a test SMS…', 'Sent: it\'s in Buggregator, under SMS.');
        });

        button('restart').addEventListener('click', function () {
            act('restart', { confirm: 1 }, 'Restarting Buggregator…', 'Buggregator restarted.');
        });

        button('settings').addEventListener('click', function () {
            act('settings', {
                listen:         part('local').checked ? 'local' : 'all',
                keep_days:      part('days').value.trim(),
                max_mb:         part('size').value.trim(),
                local_requests: part('requests').checked ? 1 : ''
            }, 'Saving…', 'Saved - Buggregator restarted.', 'settings-message');
        });

        // The password: Show / Hide and Copy (fetched when first needed)
        let secret = secretControls(part('password'), button('show'), button('copy'), function () {
            return call('password', { show: 1 }).then(function (response) {
                if (!response.ok) {
                    say(response.error, false, 'password-message');

                    return null;
                }

                return response.password;
            });
        });

        button('set').addEventListener('click', function () {
            let given = part('new').value.trim();

            act('set_password', { confirm: 1, password: given }, 'Setting the password…', 'New password in use - Buggregator restarted.', 'password-message').then(function (response) {
                if (response) {
                    secret.set(response.password);

                    part('new').value = '';
                }
            });
        });

        refresh();
    })();
    </script>
</div>
