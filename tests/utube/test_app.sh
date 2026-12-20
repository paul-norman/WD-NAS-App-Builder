#!/bin/sh
# μTube from its package (tests/common/nas.sh), with the Nginx app (tests/utube/with): its first start as its own user,
# only on the NAS itself, its web app through its site, its management page (the setup code until the first admin is
# created, then gone), its PO token settings - the Stealth Browser recipe's port and token read from its .env (a
# stand-in for its API: potoken_api.py, checked by μTube's own --doctor), the recipe going away, another service with
# its own token, bad settings refused - the source order, on the network too and back, its cron lines, removal
. /t/common/nas.sh utube
# As WD's NAS has it: no group called nogroup - nobody's own group is the share users' (1000), which Nginx's workers
# then run as
sed -i '/^nogroup:/d' /etc/group; sed -i 's/^\(nobody:[^:]*:[0-9]*:\)[0-9]*:/\11000:/' /etc/passwd
DOMAIN=nas.example.test
M=http://127.0.0.1:8105
A=$P/utube
# A request to its site through Nginx: site <path> [curl options]
site() { p=$1; shift; curl -sk -m 10 --resolve "utube.$DOMAIN:443:127.0.0.1" "$@" "https://utube.$DOMAIN$p"; }
# Whether it listens beyond the NAS itself (port 8105 = 1FA9)
listens_beyond() { awk 'NR > 1 && $4 == "0A" && index($2, ":1FA9") { print $2 }' /proc/net/tcp /proc/net/tcp6 | grep -qv '^0100007F:'; }
# Its doctor's report, from the page
doctor() { post doctor -d confirm=1 | php -r '$d=json_decode(stream_get_contents(STDIN),true); echo is_array($d) && isset($d["report"]) ? $d["report"] : "";'; }

echo '== with Nginx'
install_app nginx
wait_port 443 30 && pass 'Nginx answering' || { fail "Nginx: $(tail -n 5 /tmp/start.log)"; exit 1; }
php -r '$f=$argv[1]; $s=json_decode(file_get_contents($f),true); $s["domain"]=$argv[2]; file_put_contents($f, json_encode($s));' $P/_nginx/apps.json $DOMAIN

echo '== first start'
install_app
wait_port 8105 40 && curl -s $M/healthz | grep -q '"app":"utube","version":"1.11.1"' && pass 'answering on 8105 (μTube 1.11.1)' \
    || { fail "not answering: $(tail -n 10 /tmp/start.log; tail -n 10 /tmp/debug_apkg; tail -n 10 $D/utube.log)"; exit 1; }
PID=$(cat /var/run/utube.pid)
[ "$(awk '/^Uid:/ { print $2 }' /proc/$PID/status)" = 498 ] && [ "$(stat -c '%U %a' $D/settings)" = 'root 600' ] \
    && [ "$(stat -c '%U %a' $D/data)" = 'utube 700' ] && [ -f $D/data/utube.db ] \
    && pass 'runs as its own user (498), its database in its own folder (700), its settings root'"'"'s' || fail "user: $(grep '^Uid:' /proc/$PID/status) $(ls -la $D $D/data)"
! listens_beyond && grep -q '^LISTEN=local$' $D/settings && pass 'only on the NAS itself (127.0.0.1:8105) - with the Nginx app installed' \
    || fail "listens beyond the NAS: $(cat $D/settings)"
grep -qx 'POTOKEN=none' $D/settings && grep -qx 'SOURCE_ORDER=direct-first' $D/settings \
    && pass 'PO tokens from its built-in minter (no Stealth Browser), direct links first' || fail "settings: $(cat $D/settings)"
grep -q 'utube-daily' /var/spool/cron/crontabs/root && grep -q 'utube-update-check' /var/spool/cron/crontabs/root \
    && pass 'its daily job and weekly update check in root'"'"'s crontab' || fail "cron: $(cat /var/spool/cron/crontabs/root)"

echo '== its site'
grep -q 'proxy_pass *http://127.0.0.1:8105' $P/_nginx/sites/60-app-utube.conf 2>/dev/null && site / -H 'Accept: text/html' | grep -qi '<title>[^<]*μTube' \
    && pass "its site https://utube.$DOMAIN/ (the web app)" || fail "site: $(ls $P/_nginx/sites; site / | head -c 300)"
site /api/v1/instance | grep -q '"setupRequired":true' && pass 'its API through the site: not set up yet' || fail "instance: $(site /api/v1/instance | head -c 300)"

echo '== its page: the setup code'
page_up utube
ST=$(get status)
CODE=$(sed -n 's/.*create the first admin with setup code \([A-Z0-9]*\).*/\1/p' $D/utube.log | tail -n 1)
[ "$(echo "$ST" | j '$d["running"] && $d["answering"]')" = true ] && [ "$(echo "$ST" | j '$d["version"]')" = '"1.11.1"' ] \
    && [ -n "$CODE" ] && [ "$(echo "$ST" | j '$d["setup_code"]')" = "\"$CODE\"" ] \
    && [ "$(echo "$ST" | j '$d["site"]["url"]')" = "\"https://utube.$DOMAIN/\"" ] && [ "$(echo "$ST" | j '$d["listen"]')" = '"local"' ] \
    && [ "$(echo "$ST" | j '$d["potoken"]')" = '"none"' ] && [ "$(echo "$ST" | j '$d["stealth"]["installed"]')" = false ] \
    && pass "status: running, 1.11.1, its setup code ($CODE), its site, only through Nginx, built-in PO tokens" || fail "status: $(echo "$ST" | head -c 500)"
R=$(site /api/v1/setup -H 'Content-Type: application/json' -d "{\"setupCode\": \"$CODE\", \"username\": \"admin\", \"password\": \"A long test password 1\"}")
[ "$(get status | j '$d["setup_code"]')" = '""' ] && site /api/v1/instance | grep -q '"setupRequired":false' \
    && pass 'the first admin created with it (through the site): the code no longer shown' || fail "setup: $R"

echo '== PO tokens: the Stealth Browser on this NAS'
mkdir -p $P/_stealth-browser
printf 'PORT=13917\nHOST="127.0.0.1"\nAPI_TOKEN="Stand1nToken"\n' > $P/_stealth-browser/.env
(exec python3 /t/app/potoken_api.py 13917 Stand1nToken /tmp/potoken.log > /tmp/potoken.out 2>&1 &)
wait_port 13917 10
ST=$(get status)
[ "$(echo "$ST" | j '$d["stealth"]["installed"] && $d["stealth"]["answering"]')" = true ] && pass 'the page sees the recipe answering' \
    || fail "stealth: $(echo "$ST" | j '$d["stealth"]')"
OLD=$(cat /var/run/utube.pid); R=$(sh $A/utube_ctl.sh potoken on 2>&1)
grep -qx 'POTOKEN=stealth' $D/settings && [ "$(cat /var/run/utube.pid)" != "$OLD" ] && curl -s $M/healthz | grep -q utube \
    && tail -n 5 /tmp/debug_apkg | grep -q 'PO tokens: http://127.0.0.1:13917' \
    && pass 'its control script'"'"'s potoken on (as the recipe'"'"'s hooks run it): restarted with the recipe'"'"'s port' || fail "potoken on: $R $(tail -n 3 /tmp/debug_apkg)"
REPORT=$(doctor)
echo "$REPORT" | grep -q 'ok .*the PO token browser service answers (http://127.0.0.1:13917.*yes, 1 minter(s) open (integrity token lengths 4321)' \
    && grep -q '"auth": "Bearer Stand1nToken"' /tmp/potoken.log && echo "$REPORT" | grep -q 'ok .*database opens' \
    && pass 'its doctor (from the page) reached the service with the recipe'"'"'s token' || fail "doctor: $REPORT $(tail -n 3 /tmp/potoken.log)"
! grep -q 'Stand1nToken' $D/settings && ! ps -eo args | grep 'binaries/utub[e]' | grep -q 'Stand1nToken' \
    && pass 'the token: neither copied to its settings nor on a command line' || fail 'token leaked'
# A new token for the recipe (its settings changed): read again at the next start
sed -i 's/^API_TOKEN=.*/API_TOKEN=Changed/' $P/_stealth-browser/.env; pkill -f potoken_api.py; sleep 1
(exec python3 /t/app/potoken_api.py 13917 Changed /tmp/potoken.log > /tmp/potoken.out 2>&1 &)
wait_port 13917 10
sh $A/utube_ctl.sh restart > /dev/null 2>&1
doctor | grep -q 'ok .*yes, 1 minter(s) open' && pass "the recipe's new token used after a restart" || fail "new token: $(doctor | grep -i token)"

echo '== PO tokens: the recipe removed'
R=$(sh $A/utube_ctl.sh potoken off 2>&1)
grep -qx 'POTOKEN=none' $D/settings && tail -n 5 /tmp/debug_apkg | grep -q 'PO tokens: built in' && ! doctor | grep -q 'browser service' \
    && pass "potoken off (the recipe's pre_uninstall hook): its built-in minter" || fail "potoken off: $R $(tail -n 3 /tmp/debug_apkg)"
R=$(post playback -d potoken=stealth -d source_order=direct-first)
sh $A/utube_ctl.sh potoken on > /dev/null 2>&1; rm -rf $P/_stealth-browser; sh $A/utube_ctl.sh restart > /dev/null 2>&1
grep -q 'the Stealth Browser recipe is not installed: PO tokens from the built-in minter' /tmp/debug_apkg && curl -s $M/healthz | grep -q utube \
    && pass 'set to the recipe without it: starts with the built-in minter (says why)' || fail "no recipe: $(tail -n 3 /tmp/debug_apkg)"
R=$(post playback -d potoken=stealth -d source_order=direct-first)
echo "$R" | grep -q 'Stealth Browser recipe is not installed' && pass 'the page refuses the recipe while it isn'"'"'t installed' || fail "refused: $R"

echo '== PO tokens: another service'
R=$(post playback -d potoken=other -d url='http://127.0.0.1:13917/' -d token=Changed -d source_order=sabr-first)
ST=$(get status)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && grep -qx 'POTOKEN=other' $D/settings && grep -qx 'POTOKEN_URL=http://127.0.0.1:13917' $D/settings \
    && grep -qx 'SOURCE_ORDER=sabr-first' $D/settings && [ "$(echo "$ST" | j '$d["has_token"]')" = true ] \
    && ! echo "$ST" | grep -q Changed && [ "$(echo "$ST" | j '$d["source_order"]')" = '"sabr-first"' ] \
    && pass 'saved from the page: its address, its token (not shown back), SABR first' || fail "other: $R $(cat $D/settings)"
tail -n 5 /tmp/debug_apkg | grep -q 'PO tokens: http://127.0.0.1:13917' && doctor | grep -q 'ok .*yes, 1 minter(s) open' \
    && pass 'restarted with it: its doctor reached it with that token' || fail "other doctor: $(doctor | tail -n 8)"
R=$(post playback -d potoken=other -d url='http://127.0.0.1:13917' -d token= -d source_order=direct-first)
grep -qx 'POTOKEN_TOKEN=Changed' $D/settings && grep -qx 'SOURCE_ORDER=direct-first' $D/settings \
    && pass 'saved again with an empty token: the saved one kept' || fail "keep token: $R"
R=$(post playback -d potoken=other -d url='http://127.0.0.1:13917' -d clear_token=1 -d source_order=direct-first)
grep -qx 'POTOKEN_TOKEN=' $D/settings && doctor | grep -q 'browser service.*refused the token' \
    && pass 'its token removed: the service then refuses μTube (its doctor says so)' || fail "clear token: $R $(doctor | grep -i service)"
for BAD in 'ftp://example.com' 'http://a b' "$(printf 'http://x\nPOTOKEN=stealth')"; do
    R=$(post playback -d potoken=other --data-urlencode "url=$BAD" -d source_order=direct-first)
    [ "$(echo "$R" | j '$d["ok"]')" = false ] || { fail "bad address accepted: $BAD"; continue; }
done
R=$(post playback -d potoken=other -d url=http://127.0.0.1:13917 --data-urlencode "token=$(printf 'a b\nPOTOKEN=none')" -d source_order=direct-first)
[ "$(echo "$R" | j '$d["ok"]')" = false ] && [ "$(grep -c '^POTOKEN=' $D/settings)" = 1 ] && grep -qx 'POTOKEN=other' $D/settings \
    && pass 'bad addresses and tokens refused (other schemes, spaces, new lines)' || fail "bad token: $R $(cat $D/settings)"
R=$(post playback -d potoken=sometimes -d source_order=direct-first)
[ "$(echo "$R" | j '$d["ok"]')" = false ] && pass 'an unknown PO token source refused' || fail "unknown: $R"
post playback -d potoken=none -d source_order=direct-first > /dev/null

echo '== on the network'
OLD=$(cat /var/run/utube.pid); R=$(post restart -d confirm=1)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat /var/run/utube.pid)" != "$OLD" ] && curl -s $M/healthz | grep -q utube \
    && pass 'restarted from the page' || fail "restart: $R"
R=$(post listen -d listen=all)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && listens_beyond && grep -q '^LISTEN=all$' $D/settings && [ "$(get status | j '$d["listen"]')" = '"all"' ] \
    && pass 'on the network too (0.0.0.0:8105)' || fail "listen all: $R"
post listen -d listen=local > /dev/null
! listens_beyond && curl -s $M/healthz | grep -q utube && pass 'and back to the NAS only' || fail 'listen local'

echo '== removal'
pkill -f potoken_api.py
finish_app
! grep -q 'utube-' /var/spool/cron/crontabs/root && [ ! -f $P/_nginx/sites/60-app-utube.conf ] && [ -f $D/data/utube.db ] \
    && pass 'its cron lines and site gone, its data kept' || fail 'left behind'
finish_app nginx
