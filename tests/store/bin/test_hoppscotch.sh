# The real Hoppscotch recipe through the Store: its containers, on the NAS itself only, its address from the Nginx app's
# site, the admin's account from the wizard, accounts by invitation only, signing in by email (through a mail server of
# the test's own, with a login), its request proxy (for people signed in only, not to the NAS itself or its containers
# unless that's allowed - it needs the internet), a mail server that doesn't answer, its Nginx site, removal
. /tbin/setup.sh
REPO=https://repo.test:8443/store.json
post remove_repo -d url="$(php -r 'require $argv[1]; echo STORE_DEFAULT_REPO;' $P/store/lib/store.php)" >/dev/null; post add_repo -d url=$REPO -d confirm=1 >/dev/null
mkdir -p $P/docker; printf 'Package:\t\t\tdocker\nVersion:\t\t\t29.9.1\nAddonShowName:\t\tDocker\n' > $P/docker/apkg.rc; sh /tbin/apkg_xml.sh
python3 /tbin/repotool.py add-recipe /www/repo $PROJ/recipes/hoppscotch; post refresh >/dev/null
D=$P/_hoppscotch
H=http://127.0.0.1:3004
SITE=https://hoppscotch.nas.example.test
MAIL=/tmp/mail
# This machine's own address, as its containers reach it (the NAS's, for the recipe)
IP=$(php -r '$s = stream_socket_client("udp://1.1.1.1:53"); echo explode(":", stream_socket_get_name($s, false))[0];')
python3 /tbin/smtp.py 11025 $MAIL > /tmp/smtp.log 2>&1 &
python3 /tbin/echo.py 11080 > /tmp/echo.log 2>&1 &

# The wizard's answers: answers <mail server's port> <requests to the NAS allowed>
answers() { echo "{\"ADMIN_EMAIL\":\"boss@example.test\",\"SMTP_HOST\":\"$IP\",\"SMTP_PORT\":$1,\"SMTP_SECURITY\":\"none\",\"SMTP_USER\":\"tester\",\"SMTP_PASSWORD\":\"${3:-}\",\"MAIL_FROM\":\"hoppscotch@example.test\",\"ALLOW_NAS\":$2}"; }
log_tail() { get job >/dev/null; j '$d["log"]' | sed 's/\\n/\n/g' | tail -30; }
# A value from JSON on the input: field <PHP expression on $d>
field() { php -r '$d=json_decode(stream_get_contents(STDIN),true); echo json_encode(eval("return $argv[1];"), JSON_UNESCAPED_SLASHES);' "$1"; }
sql() { docker exec hoppscotch_postgres psql -U postgres -d hoppscotch -qAt -c "$1"; }
# Asks for a sign-in link: prints the answer - ask <email>
ask() { curl -s -m 30 -H 'Content-Type: application/json' -d "{\"email\":\"$1\"}" "$H/backend/v1/auth/signin?origin=app"; }
# Signs in with the link in the last email, keeping the cookies: sign_in <email> <cookie file>
sign_in() {
    device=$(ask "$1" | field '$d["deviceIdentifier"] ?? ""' | tr -d '"')
    last=$(ls $MAIL/*.eml 2>/dev/null | tail -n 1)
    token=$(php -r 'echo preg_match("#enter\?token=([\w-]+)#", quoted_printable_decode(file_get_contents($argv[1])), $m) ? $m[1] : "";' "$last")
    [ -n "$token" ] && [ -n "$device" ] || return 1
    # (its cookies are for HTTPS only: kept for http too, for these tests)
    curl -s -m 30 -D - -o /dev/null -H 'Content-Type: application/json' -d "{\"token\":\"$token\",\"deviceIdentifier\":\"$device\"}" $H/backend/v1/auth/verify \
        | tr -d '\r' | sed -n 's/^[Ss]et-[Cc]ookie: \([^;]*\);.*/\1/p' | tr '\n' ';' > $2
    grep -q access_token $2
}
# Sends a request through the proxy: through <JSON> [curl options] - the answer it got, decoded, in /tmp/got, and its status printed
through() {
    json=$1; shift
    curl -s -m 90 -H "Origin: $SITE" -H 'Content-Type: application/json' -H "Cookie: $(cat /tmp/boss)" -d "$json" "$@" $H/proxy > /tmp/raw
    php -r '$d=json_decode(file_get_contents("/tmp/raw"),true) ?: []; file_put_contents("/tmp/got", base64_decode($d["data"] ?? "")); echo $d["status"] ?? "none";'
}
to() { through "{\"wantsBinary\":true,\"method\":\"GET\",\"url\":\"$1\",\"headers\":{},\"params\":{},\"data\":null}"; }

get details "&kind=recipes&repo=$REPO&id=hoppscotch" >/dev/null
echo "  problems: $(j '$d["problems"]')"
post start -d job=recipe_install -d repo=$REPO -d id=hoppscotch --data-urlencode "answers=$(answers 11025 false Mail-pass-123)" >/dev/null; job_wait
[ "$JOB_STATE" = '"done"' ] && log_tail | grep -q 'The mail server answers' && pass "Hoppscotch installed through the Store: $JOB_MSG" || { fail "install: $JOB_STATE $JOB_MSG"; log_tail; }
docker stats --no-stream --format '  {{.Name}}: {{.MemUsage}}' hoppscotch hoppscotch_front hoppscotch_proxy hoppscotch_postgres
[ "$(docker port hoppscotch_front)" = '8000/tcp -> 127.0.0.1:3004' ] && [ -z "$(docker port hoppscotch)$(docker port hoppscotch_proxy)$(docker port hoppscotch_postgres)" ] \
    && [ "$(stat -c '%a' $D/.env)" = 600 ] && sed -n 's/^DATA_ENCRYPTION_KEY=//p' $D/.env | grep -qE '^[A-Za-z0-9]{32}$' \
    && pass 'published on the NAS itself only (127.0.0.1:3004); its .env root'"'"'s only, its secrets generated' || fail "ports: $(docker port hoppscotch_front)"
curl -s $H/ | sed 's/\\u002F/\//g' | grep -qF "$SITE/backend/v1" && [ "$(sql "SELECT value FROM \"InfraConfig\" WHERE name='PROXY_APP_URL'")" = "$SITE/proxy" ] && [ "$(curl -s -o /dev/null -w '%{http_code}' $H/admin/)" = 200 ] \
    && pass "its address from the Nginx app's domain ($SITE), its own proxy, its admin dashboard at /admin" || fail "address: $(cat $D/site.env)"
ENVS=$(docker inspect -f '{{json .Config.Env}}' hoppscotch hoppscotch_front hoppscotch_proxy hoppscotch_postgres)
! echo "$ENVS" | grep -q 'Mail-pass-123' && ! sql 'SELECT value FROM "InfraConfig"' | grep -q 'Mail-pass-123' && [ "$(docker exec hoppscotch_proxy id -u)" = 65534 ] && ! docker exec hoppscotch_proxy printenv | grep -q DATABASE_URL \
    && pass 'the mail password not in a container'"'"'s settings, nor readable in the database; the proxy runs as nobody' || fail 'mail password'
grep -q 'proxy_pass *http://127.0.0.1:3004' $P/_nginx/sites/60-app-hoppscotch.conf 2>/dev/null && pass 'its Nginx site' || fail "nginx: $(ls $P/_nginx/sites 2>&1)"

echo '== who can sign in'
[ "$(sql 'SELECT email, "isAdmin" FROM "User"')" = 'boss@example.test|t' ] && curl -s $H/backend/v1/onboarding/status | grep -q '"canReRunOnboarding":false' \
    && [ "$(sql "SELECT string_agg(value, ',') FROM \"InfraConfig\" WHERE name IN ('IS_FIRST_TIME_INFRA_SETUP', 'ALLOW_ANALYTICS_COLLECTION')")" = false,false ] \
    && pass 'the admin'"'"'s account made; its first-run pages closed, no statistics shared' || fail "users: $(sql 'SELECT email FROM "User"')"
ask mallory@example.test > /tmp/refused
[ "$(sql 'SELECT count(*) FROM "User"')" = 1 ] && ! grep -q deviceIdentifier /tmp/refused && ! grep -rq mallory $MAIL 2>/dev/null \
    && pass 'someone who wasn'"'"'t invited: refused, no account, no email' || fail "uninvited: $(cat /tmp/refused)"
sign_in boss@example.test /tmp/boss && curl -s -H "Cookie: $(cat /tmp/boss)" $H/backend/v1/auth/verify/admin | grep -q '"isAdmin":true' \
    && pass 'the admin signs in with the link emailed' || fail "sign in: $(ls $MAIL 2>&1) $(docker logs --tail 5 hoppscotch 2>&1)"
R=$(curl -s -m 30 -H "Cookie: $(cat /tmp/boss)" -H 'Content-Type: application/json' -d '{"query":"mutation { inviteNewUser(inviteeEmail: \"Colleague@Example.test\") { inviteeEmail } }"}' $H/backend/graphql)
echo "$R" | grep -q 'Colleague@Example.test' && sign_in colleague@example.test /tmp/colleague && curl -s -H "Cookie: $(cat /tmp/colleague)" $H/backend/v1/auth/verify/admin | grep -q '"isAdmin":false' \
    && pass 'someone invited signs in, not as an admin' || fail "invited: $R"

echo '== its request proxy'
[ "$(curl -s -H "Origin: $SITE" -H 'Content-Type: application/json' -d '{"url":"https://example.com","method":"GET"}' $H/proxy | field '$d["status"]')" = 401 ] \
    && [ "$(curl -s -H "Origin: $SITE" -H "Cookie: access_token=made.up.token" -H 'Content-Type: application/json' -d '{"url":"https://example.com","method":"GET"}' $H/proxy | field '$d["status"]')" = 401 ] \
    && [ "$(curl -s -H 'Origin: https://evil.test' -H "Cookie: $(cat /tmp/boss)" -H 'Content-Type: application/json' -d '{"url":"https://example.com","method":"GET"}' $H/proxy | field '$d["status"]')" = 403 ] \
    && pass 'only for people signed in, from Hoppscotch'"'"'s own page' || fail 'the proxy is open'
[ "$(to https://example.com/)" = 200 ] && grep -q 'Example Domain' /tmp/got && pass 'a request to the internet' || fail "internet: $(cat /tmp/got | head -c 300)"
OPEN=''

for url in "http://$IP:11080/" http://127.0.0.1:9159/ http://2130706433:9159/ 'http://[::1]:9159/' 'http://[::ffff:127.0.0.1]:9159/' http://hoppscotch:8080/ping http://front:8000/ \
    http://hoppscotch_postgres:5432/ http://169.254.169.254/ http://0.0.0.0:9159/ "http://$(docker inspect -f '{{(index .NetworkSettings.Networks "hoppscotch_web").Gateway}}' hoppscotch_proxy):11080/" file:///etc/passwd; do
    s=$(to "$url"); case "$s" in 403|400) ;; *) [ "$url" = http://hoppscotch_postgres:5432/ ] && [ "$s" = 502 ] || OPEN="$OPEN $url:$s" ;; esac
done

[ -z "$OPEN" ] && pass 'not to the NAS itself, however it'"'"'s written, nor to its containers' || fail "reached:$OPEN"

echo '== settings'
post start -d job=recipe_change -d id=hoppscotch --data-urlencode "answers=$(answers 11025 true)" >/dev/null; job_wait
[ "$JOB_STATE" = '"done"' ] && [ "$(to "http://$IP:11080/hello")" = 201 ] && [ "$(field '$d["path"]' < /tmp/got)" = '"/hello"' ] && [ "$(to http://127.0.0.1:9159/)" = 403 ] \
    && pass 'requests to the NAS allowed in the settings (still not to its containers)' || fail "allowed: $JOB_STATE $JOB_MSG $(cat /tmp/got | head -c 300)"
S=$(through "{\"wantsBinary\":true,\"method\":\"POST\",\"url\":\"http://$IP:11080/gzip?a=1\",\"headers\":{\"X-Mine\":\"yes\",\"Content-Type\":\"text/plain\"},\"params\":{\"b\":\"2 3\"},\"data\":\"caf\\u00e9\",\"auth\":{\"username\":\"u\",\"password\":\"p\"}}")
[ "$S" = 201 ] && [ "$(field '[$d["method"], $d["path"], $d["headers"]["x-mine"], $d["headers"]["authorization"], $d["body"], isset($d["headers"]["cookie"])]' < /tmp/got)" = '["POST","/gzip?a=1&b=2+3","yes","Basic dTpw","caf\u00e9",false]' ] \
    && pass 'its method, headers, parameters, login and body passed on (not Hoppscotch'"'"'s own cookie); a packed answer unpacked' || fail "request: $S $(cat /tmp/got | head -c 500)"
printf 'file contents' > /tmp/file.txt
curl -s -H "Origin: $SITE" -H "Cookie: $(cat /tmp/boss)" -H 'multipart-part-key: details-1' -F "details-1={\"method\":\"POST\",\"url\":\"http://$IP:11080/form\",\"headers\":{}}" -F name=value -F upload=@/tmp/file.txt $H/proxy | php -r '$d=json_decode(stream_get_contents(STDIN),true); echo base64_decode($d["data"]);' > /tmp/got
field '$d["body"]' < /tmp/got | grep -q 'file contents' && field '$d["body"]' < /tmp/got | grep -q 'name=\\"name\\"' && ! grep -q details-1 /tmp/got && pass 'a form with a file' || fail "form: $(head -c 400 /tmp/got)"
[ "$(to "http://$IP:11080/redirect?to=http://127.0.0.1:9159/")" = 403 ] && [ "$(to "http://$IP:11080/redirect?to=/there")" = 201 ] && pass 'redirects followed, each checked' || fail "redirect: $(cat /tmp/got)"
[ "$(sql 'SELECT count(*) FROM "User"')" = 2 ] && sign_in boss@example.test /tmp/boss && pass 'its accounts kept, and emails still sent, after a change of settings' || fail 'after the change'
# A newer version of the recipe, with the sender changed in Hoppscotch's own dashboard since
rm -rf /tmp/newer; cp -r $PROJ/recipes/hoppscotch /tmp/newer
sed -i 's/\("version": *"[^"]*\)-[0-9]*"/\1-99"/' /tmp/newer/recipe.json
python3 /tbin/repotool.py add-recipe /www/repo /tmp/newer; post refresh >/dev/null
sql "UPDATE \"InfraConfig\" SET value='changed@example.test' WHERE name='MAILER_ADDRESS_FROM'"
post start -d job=recipe_update -d id=hoppscotch --data-urlencode 'answers={}' >/dev/null; job_wait
[ "$JOB_STATE" = '"done"' ] && grep -q -- '-99"' $D/.store/installed.json && [ "$(sql "SELECT value FROM \"InfraConfig\" WHERE name='MAILER_ADDRESS_FROM'")" = changed@example.test ] \
    && sign_in boss@example.test /tmp/boss && [ "$(to https://example.com/)" = 200 ] && pass "an update keeps the email settings changed in Hoppscotch: $JOB_MSG" || { fail "update: $JOB_STATE $JOB_MSG"; log_tail; }
post start -d job=recipe_change -d id=hoppscotch --data-urlencode "answers=$(answers 11026 true)" >/dev/null; job_wait
log_tail | grep -q "didn't answer" && log_tail | grep -q "Nobody can sign in" && pass 'a mail server that doesn'"'"'t answer: said so' || { fail "wrong mail server: $JOB_STATE $JOB_MSG"; log_tail; }

echo '== removed'
post start -d job=recipe_uninstall -d id=hoppscotch -d delete_data=1 --data-urlencode 'delete=[]' >/dev/null; job_wait
[ "$JOB_STATE" = '"done"' ] && [ ! -d $D ] && [ -z "$(docker ps -aq --filter name=^hoppscotch)" ] && pass "removed: $JOB_MSG" || fail "uninstall: $JOB_STATE $JOB_MSG"

echo '== by hand (setup.sh)'
# (its paths are the NAS's own: a copy, for the test's folders)
rm -rf /tmp/byhand; cp -r $PROJ/recipes/hoppscotch /tmp/byhand; sed -i "s#/mnt/HD/HD_a2/Nas_Prog#$P#g" /tmp/byhand/setup.sh /tmp/byhand/example.env
S=/tmp/byhand/setup.sh
sh $S > /tmp/setup.log 2>&1; [ -f $D/.env ] && [ "$(stat -c '%a' $D/.env)" = 600 ] && grep -qE '^DATA_ENCRYPTION_KEY=[A-Za-z0-9]{32}$' $D/.env && ! sh $S > /tmp/setup.log 2>&1 && [ -z "$(docker ps -aq --filter name=^hoppscotch)" ] \
    && pass 'makes its settings file, and waits for it to be filled in' || { fail 'first run'; cat /tmp/setup.log; }
sed -i -e 's/^ADMIN_EMAIL=.*/ADMIN_EMAIL=boss@example.test/' -e "s/^SMTP_HOST=.*/SMTP_HOST=$IP/" -e 's/^SMTP_PORT=.*/SMTP_PORT=11025/' -e 's/^SMTP_SECURITY=.*/SMTP_SECURITY=none/' -e 's/^SMTP_USER=.*/SMTP_USER=tester/' -e 's/^SMTP_PASSWORD=.*/SMTP_PASSWORD=Mail-pass-123/' $D/.env
sh $S > /tmp/setup.log 2>&1 && grep -q 'The mail server answers' /tmp/setup.log && grep -q "Hoppscotch is at: $SITE" /tmp/setup.log && sign_in boss@example.test /tmp/boss \
    && pass 'then sets it up: the admin signs in' || { fail 'second run'; tail -20 /tmp/setup.log; }
(cd $D && docker compose down -v) > /dev/null 2>&1; rm -rf $D
true
