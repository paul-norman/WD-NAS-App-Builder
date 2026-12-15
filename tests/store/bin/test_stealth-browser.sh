# The real Stealth Browser recipe through the Store: nothing but Docker needed (the changedetection.io app optional),
# then installed - its API answering on the NAS itself only (host networking, 127.0.0.1:3917), its memory capped, its
# token required and generated, the apps told to use it (its post_install hook; stand-ins for changedetection.io's and
# μTube's control scripts);
# a local page that needs JavaScript loaded through it (rendered, not shown as automated: navigator.webdriver, a headless
# user agent) as HTML (GET and POST JSON) and a screenshot, and by changedetection.io with the app's plugin (from the
# app's package); its admin page (signed in with its token; Open: its Nginx site passing on only /admin/, or without the
# Nginx app its port - none while it's on the NAS itself only); a YouTube PO token minter opened and used (for μTube's
# SABR); a change of settings (the network too, another port: post_change, the apps restarted for it, its Nginx site and
# Open following the port); its profile volume kept across it; removal (the apps told first: its pre_uninstall hook)
. /tbin/setup.sh
REPO=https://repo.test:8443/store.json
post remove_repo -d url="$(php -r 'require $argv[1]; echo STORE_DEFAULT_REPO;' $P/store/lib/store.php)" >/dev/null; post add_repo -d url=$REPO -d confirm=1 >/dev/null
mkdir -p $P/docker; printf 'Package:\t\t\tdocker\nVersion:\t\t\t29.9.1\nAddonShowName:\t\tDocker\n' > $P/docker/apkg.rc; sh /tbin/apkg_xml.sh
python3 /tbin/repotool.py add-recipe /www/repo $PROJ/recipes/stealth-browser; post refresh >/dev/null
D=$P/_stealth-browser
API=http://127.0.0.1:3917
ANSWERS='{"PORT":3917,"HOST":"127.0.0.1","MAX_PAGES":4,"PROXY":"","TZ":"Europe/London","LANG":"en_GB.UTF-8"}'
# Listening sockets on a port (hex), as address:port from /proc/net/tcp and tcp6
listening() { awk -v p=":$1" 'NR > 1 && $4 == "0A" && substr($2, length($2) - 4) == p { print $2 }' /proc/net/tcp /proc/net/tcp6; }
docker volume rm stealth-browser_profile >/dev/null 2>&1
# changedetection.io's own Python and the app's plugin (from the app's package)
mkdir -p /tmp/cd && tar -xzf $PROJ/packages/changedetection/$(latest changedetection)/changedetection_$(latest changedetection)_amd64.tar.gz -C /tmp/cd ./binaries/python ./lib/plugins
PY=/tmp/cd/binaries/python/bin/python3

echo '== needs only Docker'
get details "&kind=recipes&repo=$REPO&id=stealth-browser" >/dev/null
[ "$(j '$d["problems"]')" = '[]' ] && pass 'installable with only the Docker app' || fail "requirements: $(j '$d["problems"]')"
# A stand-in for the app: its control script records what it's asked (and keeps the browser setting, as the app does)
mkdir -p $P/changedetection $P/_changedetection
printf 'Package:\t\t\tchangedetection\nVersion:\t\t\t0.71.1\nAddonShowName:\t\tchangedetection.io\n' > $P/changedetection/apkg.rc; sh /tbin/apkg_xml.sh
cat > $P/changedetection/changedetection_ctl.sh <<EOF
echo "\$*" >> /tmp/ctl.log
[ "\$*" = 'browser on' ] && echo 'BROWSER_URL=stealth' > $P/_changedetection/settings
[ "\$*" = 'browser off' ] && echo 'BROWSER_URL=' > $P/_changedetection/settings
exit 0
EOF
# And for μTube (its PO token source)
mkdir -p $P/utube $P/_utube
printf 'Package:\t\t\tutube\nVersion:\t\t\t1.0.0\nAddonShowName:\t\tμTube\n' > $P/utube/apkg.rc; sh /tbin/apkg_xml.sh
cat > $P/utube/utube_ctl.sh <<EOF
echo "\$*" >> /tmp/utube.log
[ "\$*" = 'potoken on' ] && echo 'POTOKEN=stealth' > $P/_utube/settings
[ "\$*" = 'potoken off' ] && echo 'POTOKEN=none' > $P/_utube/settings
exit 0
EOF

echo '== installed'
post start -d job=recipe_install -d repo=$REPO -d id=stealth-browser --data-urlencode "answers=$ANSWERS" >/dev/null; START=$(cat /tmp/body); job_wait
get job >/dev/null; LOG=$(j '$d["log"]')
[ "$JOB_STATE" = '"done"' ] && pass "installed through the Store: $JOB_MSG" || { fail "install: $JOB_STATE $JOB_MSG $START"; echo "$LOG" | tr '\\' '\n' | tail -30; }
echo "$LOG" | grep -q 'answering at http://127.0.0.1:3917' && pass 'its post_install hook waited for it to answer' || fail "hook: $(echo "$LOG" | tr '\\' '\n' | tail -5)"
echo "  $(docker inspect -f '{{.State.Status}} {{.HostConfig.NetworkMode}} {{.HostConfig.Memory}} {{.Config.Image}}' stealth-browser 2>&1)"
TOKEN=$(sed -n 's/^API_TOKEN=//p' $D/.env | tr -d "\"'")
[ ${#TOKEN} = 40 ] && [ "$(stat -c %a $D/.env)" = 600 ] && ! grep -q "$TOKEN" $D/.store/installed.json \
    && pass 'its token generated (40 characters), in .env only (600)' || fail "token: ${#TOKEN} $(stat -c %a $D/.env)"
[ "$(listening 0F4D)" = '0100007F:0F4D' ] && pass 'its API on the NAS itself only (127.0.0.1:3917)' || fail "listening: $(listening 0F4D)"
[ "$(docker inspect -f '{{.HostConfig.Memory}}' stealth-browser)" = 2147483648 ] && pass 'its memory capped at 2GB' || fail 'memory'
[ "$(cat /tmp/ctl.log 2>/dev/null)" = 'browser on' ] && grep -qx 'BROWSER_URL=stealth' $P/_changedetection/settings \
    && echo "$LOG" | grep -q 'changedetection.io now uses this browser' && pass 'the app told to use it (its post_install hook)' \
    || fail "hook: $(cat /tmp/ctl.log 2>&1)"
[ "$(cat /tmp/utube.log 2>/dev/null)" = 'potoken on' ] && grep -qx 'POTOKEN=stealth' $P/_utube/settings \
    && echo "$LOG" | grep -q 'Tube now uses this browser' && pass 'μTube told to use it for PO tokens (its post_install hook)' \
    || fail "μTube hook: $(cat /tmp/utube.log 2>&1)"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$API/?source=https://example.com/")" = 401 ] \
    && [ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Authorization: Bearer wrong' "$API/?source=https://example.com/")" = 401 ] \
    && pass 'refused without its token, or with another' || fail 'no token needed'

echo '== its admin page'
[ "$(curl -s -o /dev/null -w '%{http_code}' $API/admin/)" = 200 ] && [ "$(curl -s -o /dev/null -w '%{http_code}' $API/admin/state)" = 401 ] \
    && [ "$(curl -s -o /dev/null -w '%{http_code}' -d token=wrong $API/admin/login)" = 401 ] \
    && pass 'its sign-in page answers; its state refused before signing in, and a wrong token' || fail "admin: $(curl -s $API/admin/state | head -c 200)"
curl -s -o /dev/null -c /tmp/admin.cookies --data-urlencode "token=$TOKEN" $API/admin/login
curl -s -b /tmp/admin.cookies $API/admin/state | php -r 'exit(is_array(json_decode(stream_get_contents(STDIN), true)) ? 0 : 1);' \
    && pass 'signed in with its token: its state (as the page shows it)' || fail "admin state: $(curl -s -b /tmp/admin.cookies $API/admin/state | head -c 200)"
SITE=$P/_nginx/sites/60-app-browser.conf
get details "&kind=recipes&repo=$REPO&id=stealth-browser" >/dev/null
[ "$(j '$d["url"]')" = '"https://browser.nas.example.test/admin/"' ] && grep -q '^    location /admin/ {' $SITE \
    && ! grep -q '^    location / {' $SITE && grep -q 'proxy_pass       http://127.0.0.1:3917' $SITE && echo "$LOG" | grep -q 'answered after' \
    && pass 'Open: its Nginx site (browser), passing on only /admin/ - not the API' || fail "url: $(j '$d["url"]') $(cat $SITE 2>&1)"
# Without the Nginx app, on the NAS itself only: no Open link to its port
mv $P/nginx/lib/sites.php /tmp/sites.php
get details "&kind=recipes&repo=$REPO&id=stealth-browser" >/dev/null
[ "$(j '$d["url"]')" = '""' ] && pass 'without the Nginx app, on the NAS itself only: no Open link to its port' || fail "url: $(j '$d["url"]')"
mv /tmp/sites.php $P/nginx/lib/sites.php

echo '== a page through it'
mkdir -p /tmp/www && cat > /tmp/www/page.html <<'EOF'
<html><head><title>Test page</title></head><body><p id="out">not rendered</p>
<script>
setTimeout(function () {
    document.getElementById('out').textContent = 'rendered by javascript; webdriver=' + navigator.webdriver +
        '; agent=' + navigator.userAgent;
}, 500);
</script></body></html>
EOF
(cd /tmp/www && exec python3 -m http.server 8996 --bind 127.0.0.1 > /tmp/www.log 2>&1 &)
sleep 1
OUT=$(curl -s -D /tmp/headers -m 90 -H "Authorization: Bearer $TOKEN" "$API/?wait=1500&source=http://127.0.0.1:8996/page.html")
grep -qi '^x-upstream-status: 200' /tmp/headers && echo "$OUT" | grep -q 'rendered by javascript' \
    && pass 'a page loaded through it as HTML: its JavaScript run' || fail "fetch: $(head -c 300 /tmp/headers) $(echo "$OUT" | head -c 300) $(docker logs stealth-browser 2>&1 | tail -n 10)"
echo "$OUT" | grep -q 'webdriver=false' && ! echo "$OUT" | grep -q 'HeadlessChrome' \
    && pass 'not shown as automated: navigator.webdriver false, not a headless agent' || fail "detected: $(echo "$OUT" | grep -o 'webdriver=[^<]*')"
OUT=$(curl -s -m 90 -H "Authorization: Bearer $TOKEN" $API/ -d '{"url": "http://127.0.0.1:8996/page.html?post", "format": "source", "wait": 1500}')
echo "$OUT" | grep -q 'rendered by javascript' && pass 'and with a POSTed JSON request' || fail "POST: $(echo "$OUT" | head -c 300)"
curl -s -m 90 -H "Authorization: Bearer $TOKEN" -o /tmp/shot.png "$API/?wait=1500&screenshot=http://127.0.0.1:8996/page.html"
[ "$(head -c 4 /tmp/shot.png | tail -c 3)" = PNG ] && [ "$(stat -c %s /tmp/shot.png)" -gt 1000 ] \
    && pass "a screenshot ($(stat -c %s /tmp/shot.png) bytes PNG)" || fail "screenshot: $(head -c 200 /tmp/shot.png)"

OUT=$(PYTHONPATH=/tmp/cd/lib/plugins STEALTH_BROWSER_URL=$API STEALTH_BROWSER_TOKEN=$TOKEN ALLOW_IANA_RESTRICTED_ADDRESSES=true \
    WEBDRIVER_DELAY_BEFORE_CONTENT_READY=2 $PY - http://127.0.0.1:8996/page.html <<'EOF' 2>/tmp/fetch.err
import asyncio
import sys

import changedetectionio.content_fetchers as fetchers


async def main():
    """
    Loads the page with the app's plugin, as changedetection.io's checks do,
    and prints what it got.
    """
    page = fetchers.html_stealth_browser(screenshot_format="JPEG")
    await page.run(url=sys.argv[1], timeout=60, request_headers={})
    print(f"status={page.status_code}")
    print(f"screenshot={len(page.screenshot or b'')}")
    print(page.content)


asyncio.run(main())
EOF
)
echo "$OUT" | grep -q 'status=200' && echo "$OUT" | grep -q 'rendered by javascript' && [ "$(echo "$OUT" | sed -n 's/^screenshot=//p')" -gt 1000 ] 2>/dev/null \
    && pass "the page loaded through it by changedetection.io, with the app's plugin: rendered, a screenshot ($(echo "$OUT" | sed -n 's/^screenshot=//p') bytes JPEG)" \
    || fail "plugin: $(echo "$OUT" | head -c 300) $(tail -n 15 /tmp/fetch.err)"

echo '== a YouTube PO token minter (for μTube)'
OUT=$(curl -s -m 120 -H "Authorization: Bearer $TOKEN" -X POST $API/youtube/minters)
MINTER=$(echo "$OUT" | php -r '$d = json_decode(stream_get_contents(STDIN), true); echo is_array($d) && isset($d["id"]) ? $d["id"] : "";')
if [ -n "$MINTER" ]; then
    PO=$(curl -s -m 60 -H "Authorization: Bearer $TOKEN" $API/youtube/minters/$MINTER/mint -H 'Content-Type: application/json' -d '{"contentBinding": "dQw4w9WgXcQ"}')
    echo "$PO" | grep -q '"poToken":"[A-Za-z0-9_-]\{20,\}' && pass "a minter opened (attested by YouTube's BotGuard) and a PO token minted for a video" \
        || fail "mint: $(echo "$PO" | head -c 300)"
    curl -s -o /dev/null -m 20 -H "Authorization: Bearer $TOKEN" -X DELETE $API/youtube/minters/$MINTER
else
    fail "minter (needs the internet: YouTube): $(echo "$OUT" | head -c 300)"
fi

echo '== changed: the network too, on another port'
CHG=$(echo "$ANSWERS" | sed 's/"PORT":3917/"PORT":13917/; s/"HOST":"127.0.0.1"/"HOST":"0.0.0.0"/')
post start -d job=recipe_change -d id=stealth-browser --data-urlencode "answers=$CHG" >/dev/null; job_wait
get job >/dev/null; LOG=$(j '$d["log"]')
[ "$JOB_STATE" = '"done"' ] && echo "$LOG" | grep -q 'on port 13917 - from the network too' && [ "$(listening 365D)" = '00000000:365D' ] \
    && [ -z "$(listening 0F4D)" ] && pass 'its API on the network on port 13917 (post_change hook waited for it)' \
    || fail "change: $JOB_STATE $JOB_MSG $(listening 365D) $(echo "$LOG" | tr '\\' '\n' | tail -5)"
[ "$(sed -n 's/^API_TOKEN=//p' $D/.env | tr -d "\"'")" = "$TOKEN" ] \
    && curl -s -m 90 -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:13917/?wait=1500&source=http://127.0.0.1:8996/page.html" | grep -q 'rendered by javascript' \
    && pass 'its token kept, and pages loaded there' || fail 'token / page after the change'
grep -q 'proxy_pass       http://127.0.0.1:13917' $SITE && echo "$LOG" | grep -q 'answered after' \
    && pass 'its Nginx site follows its new port' || fail "site: $(grep proxy_pass $SITE 2>&1)"
mv $P/nginx/lib/sites.php /tmp/sites.php
get details "&kind=recipes&repo=$REPO&id=stealth-browser" >/dev/null
j '$d["url"]' | grep -q '^"http://[^"/]*:13917/admin/"$' \
    && pass "without the Nginx app, the network too: Open goes to its port ($(j '$d["url"]'))" || fail "url: $(j '$d["url"]')"
mv /tmp/sites.php $P/nginx/lib/sites.php
[ "$(tail -n 1 /tmp/ctl.log)" = 'browser on' ] && [ "$(wc -l < /tmp/ctl.log)" = 2 ] \
    && [ "$(tail -n 1 /tmp/utube.log)" = 'potoken on' ] && [ "$(wc -l < /tmp/utube.log)" = 2 ] \
    && pass 'the apps restarted for the change (they use it)' || fail "change hook: $(cat /tmp/ctl.log /tmp/utube.log)"
docker volume inspect stealth-browser_profile >/dev/null 2>&1 && docker run --rm --entrypoint test -v stealth-browser_profile:/data "$(docker inspect -f {{.Config.Image}} stealth-browser)" -d /data/profile/Default \
    && pass 'its Chrome profile in its volume (stealth-browser_profile)' || fail "profile: $(docker volume inspect stealth-browser_profile 2>&1 | head -n 12)"

echo '== removed'
post start -d job=recipe_uninstall -d id=stealth-browser -d delete_data=1 --data-urlencode 'delete=[]' >/dev/null; job_wait
[ "$JOB_STATE" = '"done"' ] && [ -z "$(docker ps -aq --filter name=^stealth-browser$)" ] && [ -z "$(listening 365D)" ] \
    && [ "$(tail -n 1 /tmp/ctl.log)" = 'browser off' ] && grep -qx 'BROWSER_URL=' $P/_changedetection/settings \
    && [ "$(tail -n 1 /tmp/utube.log)" = 'potoken off' ] && grep -qx 'POTOKEN=none' $P/_utube/settings \
    && pass "removed, the apps told first (its pre_uninstall hook): $JOB_MSG" || fail "uninstall: $JOB_STATE $JOB_MSG $(cat /tmp/ctl.log /tmp/utube.log)"
docker volume rm stealth-browser_profile >/dev/null 2>&1
true
