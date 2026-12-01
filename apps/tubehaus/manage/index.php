<?php
// TubeHaus's management page, shown inside the NAS dashboard (CenterType 1) - for NAS admins only, see
// manage_helpers.php
require __DIR__.'/manage_helpers.php';

manage_require_admin('tubehaus');

header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
?>
<div id="tubehaus-manage">
    <?php manage_styles('tubehaus-manage'); ?>

    <h2>TubeHaus</h2>
    <table>
        <tr><td>Status</td><td data-th="status">…</td></tr>
        <tr><td>Version</td><td data-th="version">-</td></tr>
        <tr><td>Address</td><td data-th="address">-</td></tr>
        <tr><td>Sign-in</td><td data-th="accounts">-</td></tr>
    </table>
    <p><a class="mg-button" data-th="link" href="#" target="_blank" rel="noopener">Open TubeHaus</a>
        <button type="button" data-th-action="restart">Restart TubeHaus</button></p>
    <p data-th="top-message"></p>

    <div data-th="setup" hidden>
        <h3>First start</h3>
        <p>Open TubeHaus and type its setup code: <b data-th="setup-code"></b>. It then asks how it'll be used
            <i>(alone, a family, anyone, or no sign-in)</i> and makes the first account. Everything else is on its
            own settings page <i>(Settings → Server settings)</i>.</p>
    </div>

    <h3>YouTube</h3>
    <p class="mg-note">TubeHaus asks YouTube itself, from the NAS's own address. Its check says whether YouTube answers,
        and whether what plays its videos <i>(Deno, yt-dlp, ffmpeg)</i> works.</p>
    <p><button type="button" data-th-action="doctor">Check YouTube access</button></p>
    <pre data-th="doctor" hidden></pre>
    <p data-th="doctor-message"></p>

    <h3>Access</h3>
    <p><label><input type="checkbox" data-th="local"> Only through the Nginx app (HTTPS)</label>
        <button type="button" data-th-action="listen">Save</button></p>
    <p class="mg-note">Otherwise it's also reachable on port 3011 from the local network, over plain HTTP. It restarts.
        TubeHaus's apps <i>(phones, TVs)</i> sign in at the same address.</p>
    <p data-th="access-message"></p>

    <details class="mg-section">
        <summary>Its latest log lines</summary>
        <pre data-th="log"></pre>
    </details>

    <p data-th="message"></p>

    <script>
    // Wrapped in a closure: nothing may leak into the dashboard's global scope (e.g. it relies on jQuery's $)
    (function () {
        <?php manage_core_script('tubehaus', 'th'); ?>

        let loaded     = false;
        let siteStates = {
            no_nginx:  'the Nginx app isn\'t set up',
            no_domain: 'set a domain in the Nginx app',
            off:       'switched off in the Nginx app'
        };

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

                // Its addresses: the Nginx app's (HTTPS), and port 3011 on the local network unless only through the
                // Nginx app
                let addresses = [];

                if (response.site.url) {
                    addresses.push(response.site.url);
                }

                if (response.listen === 'all') {
                    addresses.push(`http://${window.location.hostname}:3011/`);
                }

                let none  = 'none - turn off "Only through the Nginx app", or set the Nginx app up';
                let https = response.site.url ? '' : ` (HTTPS: ${siteStates[response.site.state]})`;

                part('address').textContent = `${addresses.join(' and ') || none}${https}`;
                part('address').className   = addresses.length ? '' : 'mg-bad';
                part('link').hidden         = !addresses.length;
                part('link').href           = addresses[0] || '#';

                let accounts = response.accounts ? 'accounts' : 'no sign-in (everyone shares one library)';

                part('accounts').textContent = !response.answering ? '-' : (response.setup ? 'not set up yet' :
                    accounts + (response.accounts && response.guests ? ', guests welcome' : ''));

                part('setup').hidden           = !(response.answering && response.setup);
                part('setup-code').textContent = response.setup_code || '(in its log)';

                if (!loaded) {
                    part('local').checked = response.listen === 'local';

                    loaded = true;
                }

                part('log').textContent = response.log.length ? response.log.join('\n') : 'Nothing logged';
            });
        }

        // Keep the page current, until the dashboard removes it
        <?php manage_timer_script(); ?>
        <?php manage_act_script(); ?>

        button('restart').addEventListener('click', function () {
            act('restart', { confirm: 1 }, 'Restarting TubeHaus…', 'TubeHaus restarted.', 'top-message');
        });

        button('doctor').addEventListener('click', function () {
            act('doctor', { confirm: 1 }, 'Checking (up to a minute)…', '', 'doctor-message').then(function (response) {
                if (!response) {
                    return;
                }

                part('doctor').hidden      = false;
                part('doctor').textContent = response.output || 'Nothing printed';

                say(response.passed ? 'Everything it needs works.' : 'Something it needs failed: see above.',
                    response.passed, 'doctor-message');
            });
        });

        button('listen').addEventListener('click', function () {
            let local = part('local').checked;

            act('listen', { listen: local ? 'local' : 'all' }, 'Saving…', local ?
                'TubeHaus is now only reachable through the Nginx app.' : 'TubeHaus is reachable on port 3011 too.',
                'access-message');
        });

        refresh();
    })();
    </script>
</div>
