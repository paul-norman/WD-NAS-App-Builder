#!/bin/sh
# Buggregator from its package (tests/common/nas.sh), with the Nginx app (tests/buggregator/with): its first start as its
# own user, SMS messages (Twilio's API and others), an email, a dump, a log line, a Sentry error and an HTTP request
# caught without a login, everything it shows needing one, its site, its management page (password, settings), removal
. /t/common/nas.sh buggregator
# As WD's NAS has it: no group called nogroup - nobody's own group is the share users' (1000), which Nginx's workers
# then run as
sed -i '/^nogroup:/d' /etc/group; sed -i 's/^\(nobody:[^:]*:[0-9]*:\)[0-9]*:/\11000:/' /etc/passwd
DOMAIN=nas.example.test
M=http://127.0.0.1:8111
# A request to its site through Nginx: site <path> [curl options]
site() { p=$1; shift; curl -sk -m 10 --resolve "buggregator.$DOMAIN:443:127.0.0.1" "$@" "https://buggregator.$DOMAIN$p"; }
# Its API, logged in: api <path> [curl options]
api() { p=$1; shift; curl -s -m 20 -u "admin:$PW" "$@" "$M$p"; }
# Waits (up to 15 seconds) for an event of a type holding a text: caught <type> <text>
caught() {
    i=0

    while [ $i -lt 15 ]; do
        api "/api/events?type=$1" | grep -qF "$2" && return 0
        sleep 1; i=$((i + 1))
    done

    return 1
}
# The addresses a port listens on (hexadecimal, as the kernel lists them): bound <port>
bound() { awk -v port=":$(printf '%04X' "$1")\$" 'NR > 1 && $4 == "0A" && $2 ~ port { sub(/:.*/, "", $2); print $2 }' /proc/net/tcp /proc/net/tcp6; }
# Buggregator's own process (behind its login), and its environment - which only its user can read here
inner() { pgrep -f "^$P/buggregator/binaries/buggregator\$" | head -n 1; }
inner_env() { setpriv --reuid=496 --regid=496 --clear-groups cat "/proc/$(inner)/environ" | tr '\0' '\n'; }
local_only() { [ -n "$(bound "$1")" ] && ! bound "$1" | grep -qv '^0100007F$'; }

echo '== with Nginx'
install_app nginx
wait_port 443 30 && pass 'Nginx answering' || { fail "Nginx: $(tail -n 5 /tmp/start.log)"; exit 1; }
php -r '$f=$argv[1]; $s=json_decode(file_get_contents($f),true); $s["domain"]=$argv[2]; file_put_contents($f, json_encode($s));' $P/_nginx/apps.json $DOMAIN

echo '== first start'
install_app
wait_port 8111 60 && PW=$(cat $D/password) && api /api/version | grep -q '2.23.0' && pass 'answering on 8111 (2.23.0)' \
    || { fail "not answering: $(tail -n 10 /tmp/start.log; tail -n 20 $D/buggregator.log)"; exit 1; }
PID=$(cat /var/run/buggregator.pid)
INNER=$(inner)
[ "$(awk '/^Uid:/ { print $2 }' /proc/$PID/status)" = 496 ] && [ "$(awk '/^Uid:/ { print $2 $3 }' /proc/$INNER/status)" = 496496 ] \
    && [ -z "$(awk '/^Groups:/ { print $2 }' /proc/$INNER/status)" ] \
    && [ "$(stat -c '%U %a' $D/password)" = 'root 600' ] && [ "$(stat -c '%U %a' $D/settings)" = 'root 600' ] \
    && [ "$(stat -c '%U %a' $D/data)" = 'buggregator 700' ] && [ "$(stat -c '%U' $D/data/buggregator.db)" = buggregator ] \
    && pass 'both run as its own user (496); settings and password root'"'"'s, its data its own' \
    || fail "user: $(grep -E '^(Uid|Groups):' /proc/$PID/status /proc/$INNER/status) $(ls -la $D $D/data)"
! tr '\0' '\n' < /proc/$PID/cmdline | grep -qF "$PW" && inner_env | grep -q '^HTTP_ADDR=' && ! inner_env | grep -qF "$PW" \
    && pass 'its password not on a command line, nor given to Buggregator' || fail 'the password can be seen'
bound 8111 | grep -qv '^0100007F$' && bound 1027 | grep -qv '^0100007F$' && local_only 8112 && local_only 8113 \
    && [ -z "$(bound 8080)$(bound 4317)$(bound 4318)" ] \
    && pass 'on the network: 8111 and 1027; Buggregator without its login (8112) and its proxy (8113) only on the NAS itself' \
    || fail "ports: 8111 $(bound 8111) 1027 $(bound 1027) 8112 $(bound 8112) 8113 $(bound 8113) 8080 $(bound 8080)"
grep -q 'buggregator-daily' /var/spool/cron/crontabs/root && grep -q 'buggregator-update-check' /var/spool/cron/crontabs/root \
    && pass 'its daily job and weekly update check in root'"'"'s crontab' || fail "cron: $(cat /var/spool/cron/crontabs/root)"

echo '== its login'
OPEN=''

for path in / /api/events /api/settings /api/projects /ws /connection/websocket /metrics //api/events /%61pi/events /mock/..%2fapi/events; do
    c=$(code --path-as-is "$M$path"); [ "$c" = 401 ] || OPEN="$OPEN $path:$c"
done

[ -z "$OPEN" ] && [ "$(code -X DELETE $M/api/events)" = 401 ] && [ "$(code -u admin:wrong $M/)" = 401 ] \
    && [ "$(code -u http-dump: $M/api/events)" = 401 ] && pass 'its interface, API and WebSocket refused without the password' || fail "open:$OPEN"
JAR=/tmp/jar; curl -s -c $JAR -u "admin:$PW" $M/ | grep -qi '<!doctype html' && grep -q buggregator_login $JAR \
    && [ "$(code -b $JAR -m 3 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' $M/connection/websocket)" = 101 ] \
    && pass 'logged in: its interface, and its WebSocket with the login'"'"'s cookie alone' || fail "login: $(cat $JAR)"
[ "$(api /api/events | j 'count($d["data"])')" = 0 ] && pass 'looking at it records nothing (the login isn'"'"'t taken for an event)' \
    || fail "events: $(api /api/events | head -c 400)"
[ "$(api /api/settings | j '[$d["ports"]["http"], $d["ports"]["smtp"], isset($d["ports"]["proxy"])]')" = '[8111,1027,false]' ] \
    && pass 'its setup instructions show the ports programs can use' || fail "ports shown: $(api /api/settings | head -c 600)"

echo '== SMS'
R=$(curl -s -u ACtest:token -d From=+15550001111 -d To=+15550002222 --data-urlencode 'Body=Your code is 482913' $M/2010-04-01/Accounts/ACtest/Messages.json)
[ "$(echo "$R" | j '$d["status"]')" = '"queued"' ] && caught sms 'Your code is 482913' && pass 'one sent as Twilio'"'"'s SDK does (its own login kept)' || fail "Twilio: $R"
[ "$(curl -s -d From=+1555 -d Body=x $M/2010-04-01/Accounts/ACtest/Messages.json | j '$d["code"]')" = 21604 ] && pass 'without a recipient: Twilio'"'"'s error' || fail 'no Twilio error'
curl -s -d api_key=k -d api_secret=s -d from=Shop -d to=447700900000 --data-urlencode 'text=Vonage says 551234' $M/sms > /dev/null
caught sms 'Vonage says 551234' && api '/api/events?type=sms' | grep -qi '"gateway":"vonage"' && pass 'another provider'"'"'s format recognised (Vonage)' || fail "Vonage: $(api '/api/events?type=sms' | head -c 500)"
(sleep 2; curl -s -d From=+1555 -d To=+15550009999 --data-urlencode 'Body=Late 771100' $M/2010-04-01/Accounts/AC1/Messages.json > /dev/null) &
R=$(api '/api/sms/messages/wait?to=15550009999&timeout=10s')
echo "$R" | grep -q 'Late 771100' && pass 'a test waits for a message with its API' || fail "wait: $R"

echo '== everything else'
printf 'From: a@example.test\r\nTo: b@example.test\r\nSubject: Reset your password\r\n\r\nhttps://example.test/reset/1\r\n' > /tmp/mail
curl -s -m 10 smtp://127.0.0.1:1027 --mail-from a@example.test --mail-rcpt b@example.test -u any:thing -T /tmp/mail
caught smtp 'Reset your password' && pass 'an email (SMTP, any login)' || fail "email: $(tail -n 5 $D/buggregator.log)"
# A VarDumper message: PHP's serialised [Data, context] in base64, as Symfony's server dumper sends it
DUMP=$(php -r '$n="Symfony\\Component\\VarDumper\\Cloner\\Data"; $p="\0".$n."\0";
    $f=[$p."data"=>[["dumped text"]],$p."position"=>0,$p."key"=>0,$p."maxDepth"=>20,$p."maxItemsPerDepth"=>-1,$p."useRefHandles"=>-1,$p."context"=>[]];
    $o="O:".strlen($n).":\"".$n."\":".substr(serialize($f),2);
    echo base64_encode("a:2:{i:0;".$o."i:1;".serialize(["timestamp"=>1.5,"source"=>["name"=>"a.php","file"=>"/a.php","line"=>1]])."}");')
php -r '$s=fsockopen("127.0.0.1",9912); fwrite($s,$argv[1]."\n"); sleep(1);' "$DUMP"
caught var-dump 'dumped text' && pass 'a Symfony VarDumper dump (its PHP reader runs)' || fail "dump: $(tail -n 5 $D/buggregator.log)"
php -r '$s=fsockopen("127.0.0.1",9913); fwrite($s,json_encode(["message"=>"a log line","context"=>[],"level"=>200,"level_name"=>"INFO","channel"=>"app","datetime"=>"2026-01-01T00:00:00+00:00","extra"=>[]])."\n"); sleep(1);'
caught monolog 'a log line' && pass 'a Monolog line' || fail 'monolog'
curl -s -H 'X-Sentry-Auth: Sentry sentry_key=sentry' -H 'Content-Type: application/json' \
    -d '{"event_id":"fc6d8c0c43fc4630ad850ee518f1b9d0","platform":"php","timestamp":1767225600,"exception":{"values":[{"type":"RuntimeException","value":"it broke"}]}}' $M/api/1/store/ > /dev/null
caught sentry 'it broke' && pass 'a Sentry error' || fail 'sentry'
curl -s -X GET -u http-dump: "$M/webhook/paid?order=77" > /dev/null
caught http-dump 'webhook/paid' && pass 'any HTTP request (http-dump@)' || fail "http: $(api '/api/events?type=http-dump' | head -c 300)"

echo '== its site'
grep -q 'proxy_pass *http://127.0.0.1:8111' $P/_nginx/sites/60-app-buggregator.conf 2>/dev/null && [ "$(site / -o /dev/null -w '%{http_code}')" = 401 ] \
    && site / -u "admin:$PW" | grep -qi '<!doctype html' && site / -u "admin:$PW" -D - -o /dev/null | grep -i '^set-cookie: buggregator_login' | grep -qi 'secure' \
    && pass "its site https://buggregator.$DOMAIN/: the login, with a secure cookie" || fail "site: $(ls $P/_nginx/sites; site / -D - | head -c 400)"
R=$(site /2010-04-01/Accounts/AC2/Messages.json -u AC2:t -d From=+1 -d To=+2 --data-urlencode 'Body=Over HTTPS 90210')
caught sms 'Over HTTPS 90210' && [ "$(site /api/events -H "Origin: https://buggregator.$DOMAIN" -u "admin:$PW" -o /dev/null -w '%{http_code}')" = 200 ] \
    && pass 'an SMS over HTTPS (as Symfony'"'"'s Twilio needs), and its API from its own page' || fail "https: $R"
N=$(api '/api/events?limit=100' | j 'count($d["data"])')
[ "$N" -gt 5 ] && ! api '/api/events?limit=100' | grep -q buggregator_login && pass "only the programs' events recorded ($N), without its login's cookie" || fail "recorded: $N"

echo '== its page'
page_up buggregator
ST=$(get status)
[ "$(echo "$ST" | j '[$d["running"], $d["answering"], $d["version"], $d["listen"], $d["keep_days"], $d["max_mb"], $d["local_requests"]]')" = '[true,true,"2.23.0","all",30,512,false]' ] \
    && [ "$(echo "$ST" | j '$d["site"]["url"]')" = "\"https://buggregator.$DOMAIN/\"" ] && pass 'status: running, 2.23.0, its site, the default settings' || fail "status: $(echo "$ST" | head -c 500)"
[ "$(post password -d show=1 | j '$d["password"]')" = "\"$PW\"" ] && pass 'the page shows the password' || fail 'password not shown'
[ "$(post test_sms -d confirm=1 | j '$d["ok"]')" = true ] && caught sms 'A test from the NAS' && pass 'its test SMS' || fail 'test SMS'
OLD=$PW; NEW='a new pass: phrase £9 $x "q"'
R=$(post set_password -d confirm=1 --data-urlencode "password=$NEW")
PW=$NEW
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat $D/password)" = "$NEW" ] && [ "$(code -u "admin:$NEW" $M/api/events)" = 200 ] \
    && [ "$(code -u "admin:$OLD" $M/api/events)" = 401 ] && [ "$(code -b $JAR $M/api/events)" = 401 ] \
    && pass 'a new password (typed, with a colon, quotes, $ and £): the old one, and its cookie, refused' || fail "new password: $R"
caught sms 'Your code is 482913' && pass 'its events kept across a restart' || fail 'events lost'
[ "$(post set_password -d confirm=1 -d password=short | j '$d["ok"]')" = false ] && pass 'a too short password refused' || fail 'short password accepted'
PW=$(post set_password -d confirm=1 | j '$d["password"]' | tr -d '"')
[ ${#PW} = 20 ] && [ "$(code -u "admin:$PW" $M/)" = 200 ] && pass 'a generated password works' || fail "generated: $PW"

echo '== its settings'
# (a web server on the NAS itself, for a captured request to be sent again to: the page's own)
EV=$(api '/api/events?type=http-dump' | j '$d["data"][0]["uuid"]' | tr -d '"')
replay() { api "/api/http-dump/$EV/replay" -X POST -H 'Content-Type: application/json' -d '{"url":"http://127.0.0.1:8080/apps/"}' -w ' %{http_code}'; }
R=$(replay)
echo "$R" | grep -qi 'local or private address' && pass 'a captured request can'"'"'t be sent on to the NAS itself' || fail "replay: $(echo "$R" | head -c 400)"
R=$(post settings -d listen=local -d keep_days=7 -d max_mb=100 -d local_requests=1)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && local_only 8111 && local_only 1027 && local_only 9912 && local_only 9913 \
    && [ "$(site / -u "admin:$PW" -o /dev/null -w '%{http_code}')" = 200 ] && pass 'only on the NAS itself: every port; its site still works' || fail "listen local: $R $(bound 8111) $(bound 1027)"
NOW=$(inner_env)
echo "$NOW" | grep -qx 'RETENTION_MAX_AGE=7d' && echo "$NOW" | grep -qx 'RETENTION_MAX_SIZE_MB=100' && ! replay | grep -qi 'local or private address' \
    && pass 'how long and how much it keeps, and requests to the local network allowed' || fail "settings: $NOW $(replay | head -c 300)"
[ "$(post settings -d keep_days=x -d max_mb=100 | j '$d["ok"]')" = false ] && [ "$(post settings -d keep_days=1 -d max_mb=1 | j '$d["ok"]')" = false ] \
    && [ "$(post settings -d max_mb=100 --data-urlencode "keep_days=1
LISTEN=all" | j '$d["ok"]')" = false ] && [ "$(get status | j '$d["keep_days"]')" = 7 ] && pass 'settings that aren'"'"'t numbers, or too small, refused' || fail 'bad settings accepted'
printf 'mocks:\n  - method: GET\n    path: /hello\n    body: from the file\n' > $D/buggregator.yaml
post settings -d listen=all -d keep_days=0 -d max_mb=512 > /dev/null
[ "$(curl -s $M/mock/hello)" = 'from the file' ] && bound 8111 | grep -qv '^0100007F$' && pass 'its own configuration file read (a mock rule), answered without a login; on the network again' \
    || fail "yaml: $(curl -s $M/mock/hello | head -c 200) $(tail -n 5 $D/buggregator.log)"

echo '== stopping'
kill -9 "$(cat /var/run/buggregator.pid)"; sleep 3
[ -z "$(bound 8112)" ] && sh $P/buggregator/buggregator_ctl.sh start > /dev/null && [ "$(code -u "admin:$PW" $M/)" = 200 ] \
    && pass 'its login killed: Buggregator goes with it, and it starts again' || fail "left behind: $(bound 8112)"
finish_app
[ -z "$(bound 8111)$(bound 8112)$(bound 1027)" ] && ! grep -q 'buggregator-' /var/spool/cron/crontabs/root \
    && [ ! -f $P/_nginx/sites/60-app-buggregator.conf ] && [ -f $D/data/buggregator.db ] \
    && pass 'nothing left running, its cron lines and site gone, its data kept' || fail 'left behind'
finish_app nginx
