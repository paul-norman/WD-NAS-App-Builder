<?php
// μTube's management page, shown inside the NAS dashboard (CenterType 1) - for NAS admins only, see manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('utube');

header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
?>
<div id="utube-manage">
    <?php manage_styles('utube-manage'); ?>

    <h2>μTube</h2>
    <table>
        <tr><td>Status</td><td data-ut="status">…</td></tr>
        <tr><td>Version</td><td data-ut="version">-</td></tr>
        <tr><td>Address</td><td data-ut="address">-</td></tr>
        <tr data-ut="setup-row" hidden><td>Setup code</td><td><code data-ut="setup-code"></code></td></tr>
    </table>
    <p class="mg-note" data-ut="setup-note" hidden>No admin yet: open μTube and create the first admin account with
        this setup code. Until then (and afterwards, by default) guests on the local network can watch.</p>
    <p><a class="mg-button" data-ut="link" href="#" target="_blank" rel="noopener">Open μTube</a>
        <button type="button" data-ut-action="restart">Restart μTube</button></p>

    <h3>Playback</h3>
    <p>μTube plays YouTube's direct links first, and falls back to SABR - YouTube's own streaming, which needs a PO token
        for each video. YouTube only accepts tokens made in a real browser.</p>
    <p><b>PO tokens from:</b></p>
    <p><label><input type="radio" name="utube-potoken" value="stealth" data-ut="potoken-stealth">
        The Stealth Browser on this NAS <span data-ut="stealth-state"></span></label><br>
        <label><input type="radio" name="utube-potoken" value="other" data-ut="potoken-other">
        A browser service on another machine</label><br>
        <label><input type="radio" name="utube-potoken" value="none" data-ut="potoken-none">
        μTube's built-in minter (YouTube now rejects its tokens: SABR then fails)</label></p>
    <div data-ut="other-box" hidden>
        <p><label>Its address <input type="text" size="34" data-ut="potoken-url"
            placeholder="http://192.168.1.20:3917"></label></p>
        <p><label>Its API token <input type="password" size="34" autocomplete="off" data-ut="potoken-token"></label>
            <button type="button" data-ut-action="show-token">Show</button>
            <span class="mg-note" data-ut="token-state"></span></p>
        <p><label><input type="checkbox" data-ut="clear-token"> Remove the saved token</label></p>
        <p class="mg-note">It must be on the same internet connection as the NAS: YouTube expects tokens from the
            address that streams.</p>
    </div>
    <p><label>Play first <select data-ut="source-order">
        <option value="direct-first">Direct links, then SABR (recommended)</option>
        <option value="sabr-first">SABR, then direct links</option>
    </select></label></p>
    <p><button type="button" data-ut-action="playback">Save</button>
        <button type="button" data-ut-action="doctor">Check YouTube access</button></p>
    <p data-ut="playback-message"></p>
    <pre data-ut="doctor" hidden></pre>
    <p class="mg-note">The Stealth Browser is a recipe in the Store: once it's installed, μTube uses it (with its
        token) without anything to fill in here. It restarts when saved.</p>

    <h3>Access</h3>
    <p><label><input type="checkbox" data-ut="local"> Only through the Nginx app (HTTPS)</label>
        <button type="button" data-ut-action="listen">Save</button></p>
    <p data-ut="listen-message"></p>
    <p class="mg-note">Otherwise it's also reachable on port 8105 from the local network, over plain HTTP. The app
        ("Install app" in the browser) needs HTTPS. It restarts.</p>

    <details class="mg-section">
        <summary>Its latest log lines</summary>
        <pre data-ut="log"></pre>
    </details>

    <p data-ut="message"></p>

    <script>
    // Wrapped in a closure: nothing may leak into the dashboard's global scope (e.g. it relies on jQuery's $)
    (function () {
        <?php manage_core_script('utube', 'ut'); ?>

        let loaded     = false;
        let hasToken   = false;
        let siteStates = {
            no_nginx:  'the Nginx app isn\'t set up',
            no_domain: 'set a domain in the Nginx app',
            off:       'switched off in the Nginx app'
        };

        /**
         * The PO token source chosen on the page.
         *
         * @return {string} stealth, other or none
         */
        function chosenSource() {
            let chosen = document.querySelector('#utube-manage input[name="utube-potoken"]:checked');

            return chosen ? chosen.value : 'none';
        }

        /**
         * Shows the other service's address and token only when that's the choice.
         *
         * @return {void}
         */
        function showOther() {
            part('other-box').hidden = chosenSource() !== 'other';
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

                // Its addresses: the Nginx app's (HTTPS), and port 8105 on the local network unless only through the
                // Nginx app
                let addresses = [];

                if (response.site.url) {
                    addresses.push(response.site.url);
                }

                if (response.listen === 'all') {
                    addresses.push(`http://${window.location.hostname}:8105/`);
                }

                let none  = 'none - turn off "Only through the Nginx app", or set the Nginx app up';
                let https = response.site.url ? '' : ` (HTTPS: ${siteStates[response.site.state]})`;

                part('address').textContent = `${addresses.join(' and ') || none}${https}`;
                part('address').className   = addresses.length ? '' : 'mg-bad';
                part('link').hidden         = !addresses.length;
                part('link').href           = addresses[0] || '#';

                part('setup-code').textContent = response.setup_code;
                part('setup-row').hidden       = !response.setup_code;
                part('setup-note').hidden      = !response.setup_code;

                let stealth = response.stealth;
                let state   = part('stealth-state');

                state.textContent = !stealth.installed ? '(not installed: add it from the Store)'
                    : (stealth.answering ? '(answering)' : '(installed, not answering)');
                state.className   = stealth.installed && stealth.answering ? 'mg-ok' : 'mg-bad';

                hasToken = response.has_token;
                part('token-state').textContent = hasToken ? 'A token is saved: leave empty to keep it' : 'None saved';

                if (!loaded) {
                    part('local').checked                       = response.listen === 'local';
                    part(`potoken-${response.potoken}`).checked = true;
                    part('potoken-url').value                   = response.potoken_url;
                    part('source-order').value                  = response.source_order;
                    showOther();

                    loaded = true;
                }

                part('log').textContent = response.log.length ? response.log.join('\n') : 'Nothing logged';
            });
        }

        // Keep the page current, until the dashboard removes it
        <?php manage_timer_script(); ?>
        <?php manage_act_script(); ?>

        document.querySelectorAll('#utube-manage input[name="utube-potoken"]').forEach(function (radio) {
            radio.addEventListener('change', showOther);
        });

        button('show-token').addEventListener('click', function () {
            let input  = part('potoken-token');
            let hidden = input.type === 'password';

            input.type       = hidden ? 'text' : 'password';
            this.textContent = hidden ? 'Hide' : 'Show';
        });

        button('restart').addEventListener('click', function () {
            act('restart', { confirm: 1 }, 'Restarting μTube…', 'μTube restarted.');
        });

        button('playback').addEventListener('click', function () {
            let data = { potoken: chosenSource(), source_order: part('source-order').value };

            if (data.potoken === 'other') {
                data.url         = part('potoken-url').value;
                data.token       = part('potoken-token').value;
                data.clear_token = part('clear-token').checked ? 1 : '';
            }

            act('playback', data, 'Saving and restarting μTube…', 'Saved: μTube restarted.', 'playback-message')
                .then(function (response) {
                    if (response) {
                        part('potoken-token').value = '';
                        part('clear-token').checked = false;
                    }
                });
        });

        button('doctor').addEventListener('click', function () {
            let report = part('doctor');

            report.hidden = true;
            say('Checking (up to a minute)…', true, 'playback-message');
            call('doctor', { confirm: 1 }).then(function (response) {
                if (!response.ok) {
                    say(response.error, false, 'playback-message');

                    return;
                }

                let good = /All good/.test(response.report);

                say(good ? 'All good.' : 'Something is wrong: see the report below.', good, 'playback-message');
                report.textContent = response.report;
                report.hidden      = false;
            });
        });

        button('listen').addEventListener('click', function () {
            let local = part('local').checked;

            act('listen', { listen: local ? 'local' : 'all' }, 'Saving…', local ?
                'μTube is now only reachable through the Nginx app.' : 'μTube is reachable on port 8105 too.',
                'listen-message');
        });

        refresh();
    })();
    </script>
</div>
