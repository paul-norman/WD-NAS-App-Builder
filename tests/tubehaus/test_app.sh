#!/bin/sh
# The TubeHaus app from its package (tests/common/nas.sh), with the Nginx app (tests/tubehaus/with): its first start as
# its own user, only on the NAS itself, its SABR helper (Deno), the app's front (the web app's pages and files, its
# sign-in pages, robots.txt, its privacy headers), the setup code on the page, setting it up for accounts, who may come
# in (a browser sent to /login, anything else refused, addresses made to look open too, a signed-in one let in), its site through Nginx (a Secure cookie
# over HTTPS), on the network too (plain HTTP: X-Forwarded-* from the network not trusted), TubeHaus's own checks (they
# ask YouTube, when the test machine can reach it: not required), a restart (its helpers stopped with it), removal
. /t/common/nas.sh tubehaus
# As WD's NAS has it: no group called nogroup - nobody's own group is the share users' (1000), which Nginx's workers
# then run as
sed -i '/^nogroup:/d' /etc/group; sed -i 's/^\(nobody:[^:]*:[0-9]*:\)[0-9]*:/\11000:/' /etc/passwd
DOMAIN=nas.example.test
M=http://127.0.0.1:3011
S=$D/state
# A request to its site through Nginx: site <path> [curl options]
site() { p=$1; shift; curl -sk -m 10 --resolve "tubehaus.$DOMAIN:443:127.0.0.1" "$@" "https://tubehaus.$DOMAIN$p"; }
# Whether it listens beyond the NAS itself (port 3011 = 0BC3)
listens_beyond() { awk 'NR > 1 && $4 == "0A" && index($2, ":0BC3") { print $2 }' /proc/net/tcp /proc/net/tcp6 | grep -qv '^0100007F:'; }
# The headers of a sign-in (as paul): login <base address> [curl options]
login() { b=$1; shift; curl -sk -m 10 -D - -o /dev/null -H 'Content-Type: application/json' -d '{"username":"paul","password":"Secret pass ^1"}' "$@" "$b/api/p/auth/login"; }
# The processes TubeHaus started (their command lines)
helpers() { for f in /proc/[0-9]*/stat; do awk -v p="$(cat /var/run/tubehaus.pid)" '$4 == p { print $1 }' "$f"; done 2>/dev/null; }

echo '== with Nginx'
install_app nginx
wait_port 443 30 && pass 'Nginx answering' || { fail "Nginx: $(tail -n 5 /tmp/start.log)"; exit 1; }
php -r '$f=$argv[1]; $s=json_decode(file_get_contents($f),true); $s["domain"]=$argv[2]; file_put_contents($f, json_encode($s));' $P/_nginx/apps.json $DOMAIN

echo '== first start'
install_app
wait_port 3011 60 && curl -s $M/api/p/health | grep -q '"ok": true' && pass 'answering on 3011 (its health check)' \
    || { fail "not answering: $(tail -n 10 /tmp/start.log; tail -n 20 $D/tubehaus.log)"; exit 1; }
PID=$(cat /var/run/tubehaus.pid)
[ "$(awk '/^Uid:/ { print $2 }' /proc/$PID/status)" = 499 ] && [ "$(stat -c '%U %a' $D/settings)" = 'root 600' ] \
    && [ "$(stat -c '%U %a' $S)" = 'tubehaus 700' ] \
    && pass 'runs as its own user (499), its settings root'"'"'s, its data its own' || fail "user: $(grep '^Uid:' /proc/$PID/status) $(ls -la $D)"
! listens_beyond && grep -q '^LISTEN=local$' $D/settings && pass 'only on the NAS itself (127.0.0.1:3011) - with the Nginx app installed' \
    || fail "listens beyond the NAS: $(cat $D/settings)"
grep -q 'tubehaus-daily' /var/spool/cron/crontabs/root && grep -q 'tubehaus-update-check' /var/spool/cron/crontabs/root \
    && pass 'its daily job and weekly update check in root'"'"'s crontab' || fail "cron: $(cat /var/spool/cron/crontabs/root)"
wait_port 3033 60 && grep -q 'listening on 127.0.0.1:3033' $D/tubehaus.log && [ -n "$(helpers)" ] \
    && pass 'its SABR helper (Deno) running, on the NAS itself' || fail "SABR: $(grep -i sabr $D/tubehaus.log | tail -n 5)"
grep -q 'YouTube engine$' $D/tubehaus.log && ! grep -q 'through 127.0.0.1:40000' $D/tubehaus.log \
    && pass 'YouTube asked directly (no WARP)' || fail "proxy: $(grep start $D/tubehaus.log)"
# (the NAS has no certificate authorities in /etc/ssl: its Python is pointed at certifi's, bundled - checked in its control
# script, as its running process's environment can't be read here: it switched user, and the container can't ptrace)
CA=$(sed -n 's/^ *export SSL_CERT_FILE="${BIN}\(.*\)"$/\1/p' $P/tubehaus/tubehaus_ctl.sh)
CA=${CA:+$P/tubehaus/binaries$CA}
[ -n "$CA" ] && [ "$(grep -c 'BEGIN CERTIFICATE' "$CA")" -gt 100 ] \
    && SSL_CERT_DIR=/nonexistent SSL_CERT_FILE="$CA" $P/tubehaus/binaries/python/bin/python3 -c \
        'import ssl; assert ssl.create_default_context().cert_store_stats()["x509_ca"] > 100' \
    && pass "its Python trusts the bundled certificate authorities ($CA)" || fail "certificate authorities: '$CA'"
# (no pre-loading: from one home address its extra lookups get it rate-limited by YouTube; and the server patched to
# pause when YouTube says so, as for its bot check)
grep -q '^ *export HT_VID_PREFETCH=0$' $P/tubehaus/tubehaus_ctl.sh \
    && grep -q "content isn't available, try again later" $P/tubehaus/binaries/tubehaus/server/tubehaus/core/warp.py \
    && pass 'no pre-loading, and a pause when YouTube rate-limits it' || fail 'pre-loading / rate-limit pause'

echo '== its front'
H=$(curl -s -D - -o /tmp/index.html -H 'Accept: text/html' $M/)
grep -q 'app.css?v=3.1.1' /tmp/index.html && echo "$H" | grep -qi '^X-Content-Type-Options: nosniff' \
    && echo "$H" | grep -qi '^Referrer-Policy: same-origin' && ! echo "$H" | grep -qi '^Server:' \
    && pass 'the web app at / (stamped with its version), with the privacy headers and no Server header' || fail "index: $H"
[ "$(code -H 'Accept: text/html' "$M/watch?v=aaaaaaaaaaa")" = 200 ] && [ "$(code -H 'Accept: text/html' $M/@somechannel)" = 200 ] \
    && curl -s -H 'Accept: text/html' $M/feed/subscriptions | grep -q '/y/main.js' \
    && pass 'its pages (/watch, /@channel, /feed/...) are the web app' || fail 'pages'
[ "$(code $M/y/app.css)" = 200 ] && curl -s -D - -o /dev/null $M/y/core.js | grep -qi '^Content-Type: text/javascript' \
    && [ "$(code -H "If-None-Match: $(curl -s -D - -o /dev/null $M/y/app.css | sed -n 's/^ETag: //Ip' | tr -d '\r')" $M/y/app.css)" = 304 ] \
    && [ "$(code $M/y/nothing.js)" = 404 ] && [ "$(code --path-as-is $M/y/../../server/tubehaus_server.py)" = 404 ] \
    && pass 'its files (with their types, 304 when unchanged; nothing outside web/)' || fail 'files'
curl -s $M/login | grep -qi '<html' && curl -s $M/robots.txt | grep -q 'Disallow: /' \
    && ! curl -s -H 'Accept: text/html' "$M/watch?v=x&classic=1" | grep -q '/y/main.js' \
    && pass 'its sign-in page, robots.txt (no search engines), classic pages left to the server' || fail 'login / robots'

OLD_TV='Mozilla/5.0 (Web0S; Linux/SmartTV) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/79.0.3945.79 Safari/537.36'
curl -s -A "$OLD_TV" -H 'Accept: text/html' $M/ | cmp -s - $P/tubehaus/binaries/tubehaus/web/old/index.html \
    && grep -q 'app.css?v=3.1.1' $P/tubehaus/binaries/tubehaus/web/old/index.html \
    && curl -s -A "$OLD_TV" $M/y/core.js | cmp -s - $P/tubehaus/binaries/tubehaus/web/old/y/core.js \
    && [ "$(code -A "$OLD_TV" $M/y/app.css)" = 200 ] && pass 'an older TV: its own copy of the web app' || fail 'older TV'
FONT=$(basename "$(ls $P/tubehaus/binaries/tubehaus/web/y/font/*.woff2 | head -n 1)")
curl -s -D - -o /dev/null $M/y/font/$FONT | grep -qi '^Cache-Control: private, max-age=2592000' \
    && curl -s -D - -o /dev/null $M/y/core.js | grep -qi '^Cache-Control: no-cache' \
    && pass 'its fonts kept by the browser, its scripts checked each time' || fail 'caching'

echo '== its page'
page_up tubehaus
ST=$(get status)
CODE=$(cat $S/setup-code.txt)
[ "$(echo "$ST" | j '$d["running"] && $d["answering"] && $d["setup"]')" = true ] && [ "$(echo "$ST" | j '$d["version"]')" = '"3.1.1"' ] \
    && [ "$(echo "$ST" | j '$d["setup_code"]')" = "\"$CODE\"" ] && [ "$(echo "$ST" | j '$d["site"]["url"]')" = "\"https://tubehaus.$DOMAIN/\"" ] \
    && [ "$(echo "$ST" | j '$d["listen"]')" = '"local"' ] \
    && pass "status: running, 3.1.1, not set up yet with its setup code ($CODE), its site, only through Nginx" || fail "status: $(echo "$ST" | head -c 400)"
grep -q "its address: https://tubehaus.$DOMAIN)" /tmp/debug_apkg && pass 'its address: its site' || fail "address: $(grep 'its address' /tmp/debug_apkg)"

echo '== set up, and who may come in'
R=$(curl -s -H 'Content-Type: application/json' -d '{"code":"000000","mode":"solo","username":"paul","password":"Secret pass ^1"}' $M/api/p/server/setup)
echo "$R" | grep -q 'setup code' && pass 'a wrong setup code refused' || fail "wrong code: $R"
R=$(curl -s -H 'Content-Type: application/json' -d "{\"code\":\"$CODE\",\"mode\":\"solo\",\"username\":\"paul\",\"password\":\"Secret pass ^1\"}" $M/api/p/server/setup)
ST=$(get status)
echo "$R" | grep -q '"ok": true' && [ "$(echo "$ST" | j '!$d["setup"] && $d["accounts"] && $d["setup_code"] === ""')" = true ] \
    && [ ! -f $S/setup-code.txt ] && pass 'set up for one person (paul): accounts, its code gone' || fail "setup: $R $ST"
[ "$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H 'Accept: text/html' $M/feed/history)" = "302 $M/login?r=%2Ffeed%2Fhistory" ] \
    && [ "$(code "$M/api/v1/search?q=x")" = 401 ] && [ "$(code -X POST -d x $M/api/p/yt/lib)" = 401 ] \
    && [ "$(code $M/y/app.css)" = 200 ] && [ "$(code $M/login)" = 200 ] && [ "$(code $M/api/p/health)" = 200 ] \
    && pass 'without a sign-in: a browser sent to /login, the API refused - the sign-in page, files and health open' || fail 'gate'
# (an address let in as open but answered as another one: a stream behind the sign-in's own address, as in TubeHaus's
# GHSA-4hpm-prrr-pwhw, or an open address before a #, which only the front would cut off)
BAD=; for u in '/api/p/auth/hls/aaaaaaaaaaa.m3u8' '/api/p/auth/latest_version?id=aaaaaaaaaaa&itag=18' \
    '/api/p/health#/latest_version?id=aaaaaaaaaaa&itag=18' '/login#/api/p/hls/aaaaaaaaaaa.m3u8' '/y/../api/p/hls/aaaaaaaaaaa.m3u8'; do
    # (sent as written: curl would leave out what follows a #)
    C=$(curl -s -m 20 -o /dev/null -w '%{http_code}' --path-as-is --request-target "$u" $M/)
    case "$C" in 401 | 404) ;; *) BAD="$BAD $u=$C" ;; esac
done
[ -z "$BAD" ] && [ "$(code -X POST -d x $M/y/api/p/yt/lib)" = 405 ] \
    && pass 'an address made to look like an open one: refused' || fail "let in:$BAD"
BOT='Mozilla/5.0 (compatible; Discordbot/2.0; +https://discordapp.com)'
curl -s -m 20 -A "$BOT" "$M/watch?v=aaaaaaaaaaa" | grep -q 'og:title' && [ "$(code -A "$BOT" $M/feed/history)" = 401 ] \
    && [ "$(code -A "$BOT" "$M/api/v1/search?q=x")" = 401 ] && [ "$(code -A "$BOT" -X POST -d x $M/shorts/api/p/yt/lib)" = 401 ] \
    && pass 'a chat app: the preview of a shared link, nothing else' || fail 'link preview'
K=$(login $M | sed -n 's/^Set-Cookie: \([^;]*\);.*/\1/Ip')
[ -n "$K" ] && [ "$(code -H 'Accept: text/html' -H "Cookie: $K" $M/feed/history)" = 200 ] \
    && [ "$(curl -s -H "Cookie: $K" $M/api/p/auth/me | j '$d["user"]')" = '"paul"' ] \
    && pass 'signed in: let in' || fail "signed in: $K"

echo '== its site'
grep -q 'proxy_pass *http://127.0.0.1:3011' $P/_nginx/sites/60-app-tubehaus.conf 2>/dev/null && site / -H 'Accept: text/html' -H "Cookie: $K" | grep -q 'app.css?v=3.1.1' \
    && pass "its site https://tubehaus.$DOMAIN/ (the web app, signed in)" || fail "site: $(ls $P/_nginx/sites; site / -H "Cookie: $K" | head -c 300)"
login "https://tubehaus.$DOMAIN" --resolve "tubehaus.$DOMAIN:443:127.0.0.1" | grep -i '^Set-Cookie' | grep -q 'Secure' \
    && pass 'its sign-in cookie Secure over HTTPS (through Nginx)' || fail 'cookie flags'

echo '== on the network'
R=$(post listen -d listen=all)
IP=$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
[ "$(echo "$R" | j '$d["ok"]')" = true ] && listens_beyond && grep -q '^LISTEN=all$' $D/settings && [ "$(get status | j '$d["listen"]')" = '"all"' ] \
    && [ "$(code http://$IP:3011/y/app.css)" = 200 ] && pass "on the network too (http://$IP:3011)" || fail "listen all: $R"
LAN=$(login http://$IP:3011 -H 'X-Forwarded-Proto: https' | grep -i '^Set-Cookie')
[ -n "$LAN" ] && ! echo "$LAN" | grep -q 'Secure' \
    && pass 'over plain HTTP on the network: its cookie not Secure (X-Forwarded-Proto from the network not trusted)' || fail 'forwarded header trusted'
post listen -d listen=local > /dev/null
! listens_beyond && [ "$(code $M/y/app.css)" = 200 ] && pass 'and back to the NAS only' || fail 'listen local'

echo '== its checks, a restart'
R=$(post doctor -d confirm=1)
echo "$R" | j '$d["output"]' | grep -q 'yt-dlp (live streams) .*binaries/bin/yt-dlp' \
    && echo "$R" | j '$d["output"]' | grep -q 'ffmpeg (HD downloads) .*binaries/bin/ffmpeg' \
    && pass "TubeHaus's own checks from the page (its yt-dlp and ffmpeg found; YouTube: $(echo "$R" | j '$d["passed"]'))" || fail "doctor: $(echo "$R" | head -c 600)"
OLD=$(cat /var/run/tubehaus.pid); OLD_HELPERS=$(helpers); R=$(post restart -d confirm=1)
GONE=1; for h in $OLD_HELPERS; do [ -d /proc/$h ] && GONE=0; done
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat /var/run/tubehaus.pid)" != "$OLD" ] && [ $GONE = 1 ] && wait_port 3033 60 \
    && [ "$(code -H "Cookie: $K" -H 'Accept: text/html' $M/feed/history)" = 200 ] \
    && pass 'restarted from the page (its old helpers stopped, a new SABR helper; still signed in)' || fail "restart: $R"

echo '== removal'
finish_app
! grep -q 'tubehaus-' /var/spool/cron/crontabs/root && [ ! -f $P/_nginx/sites/60-app-tubehaus.conf ] && [ -f $S/config.json ] \
    && ! listening 3033 && pass 'its cron lines and site gone, its helper stopped, its data kept' || fail 'left behind'
finish_app nginx
