#!/bin/sh
# FileBrowser Quantum from its package (tests/common/nas.sh), with the Nginx app (tests/filebrowser/with): its first
# start as its own user in the share group, only on the NAS itself, its admin account made by the app (no first-login
# password change left), the Public share offered, a file uploaded into it, its site, its management page (password,
# folders, where it listens), removal
. /t/common/nas.sh filebrowser
# As WD's NAS has it: no group called nogroup - nobody's own group is the share users' (1000), which Nginx's workers
# then run as
sed -i '/^nogroup:/d' /etc/group; sed -i 's/^\(nobody:[^:]*:[0-9]*:\)[0-9]*:/\11000:/' /etc/passwd
DOMAIN=nas.example.test
M=http://127.0.0.1:8110
# A request to its site through Nginx: site <path> [curl options]
site() { p=$1; shift; curl -sk -m 10 --resolve "filebrowser.$DOMAIN:443:127.0.0.1" "$@" "https://filebrowser.$DOMAIN$p"; }
# Whether it listens beyond the NAS itself (port 8110 = 1FAE)
listens_beyond() { awk 'NR > 1 && $4 == "0A" && index($2, ":1FAE") { print $2 }' /proc/net/tcp /proc/net/tcp6 | grep -qv '^0100007F:'; }
enc() { php -r 'echo rawurlencode($argv[1]);' "$1"; }
# Logs in: login <user> <password> - prints the token (a JWT), or the HTTP status and answer
login() { curl -s -m 10 -X POST -H "X-Password: $(enc "$2")" "$M/api/auth/login?username=$1"; }
# login_code <user> <password> - the HTTP status
login_code() { curl -s -m 10 -o /dev/null -w '%{http_code}' -X POST -H "X-Password: $(enc "$2")" "$M/api/auth/login?username=$1"; }
# An API request with a token: api <token> <path> [curl options]
api() { t=$1; p=$2; shift 2; curl -s -m 10 -H "Authorization: Bearer $t" "$@" "$M$p"; }

echo '== with Nginx'
install_app nginx
wait_port 443 30 && pass 'Nginx answering' || { fail "Nginx: $(tail -n 5 /tmp/start.log)"; exit 1; }
php -r '$f=$argv[1]; $s=json_decode(file_get_contents($f),true); $s["domain"]=$argv[2]; file_put_contents($f, json_encode($s));' $P/_nginx/apps.json $DOMAIN

echo '== first start'
echo 'hello' > $V/Public/hello.txt
install_app
wait_port 8110 60 && [ "$(curl -s $M/health)" = '{"message":"ok"}' ] && pass 'answering on 8110 (/health)' \
    || { fail "not answering: $(tail -n 10 /tmp/start.log; tail -n 20 $D/filebrowser.log)"; exit 1; }
PID=$(cat /var/run/filebrowser.pid)
[ "$(awk '/^Uid:/ { print $2 }' /proc/$PID/status)" = 497 ] && [ "$(awk '/^Gid:/ { print $2 }' /proc/$PID/status)" = 1000 ] \
    && [ "$(stat -c '%U %a' $D/settings.json)" = 'root 600' ] && [ "$(stat -c '%U %a' $D/admin_password)" = 'root 600' ] \
    && [ "$(stat -c '%U %a' $D/data)" = 'filebrowser 700' ] && [ "$(stat -c '%U' $D/data/filebrowser.sqlite)" = filebrowser ] \
    && pass 'runs as its own user (497) in the share group; settings and password root'"'"'s, its database its own' \
    || fail "user: $(grep -E '^(Uid|Gid):' /proc/$PID/status) $(ls -la $D $D/data)"
! listens_beyond && php -r 'exit(json_decode(file_get_contents($argv[1]),true)["listen"]==="local"?0:1);' $D/settings.json \
    && pass 'only on the NAS itself (127.0.0.1:8110) - with the Nginx app installed' || fail "listens beyond the NAS: $(cat $D/settings.json)"
php -r '$c=json_decode(file_get_contents($argv[1]),true); $s=$c["server"]["sources"]; exit(count($s)==1 && $s[0]["name"]==="Public" && $s[0]["path"]===$argv[2] && $c["auth"]["methods"]["password"]["signup"]===false && $c["http"]["externalUrl"]==="https://filebrowser.".$argv[3] ? 0 : 1);' $D/config/config.yaml $V/Public $DOMAIN \
    && pass 'its configuration: the Public share, no sign-ups, share links at its site' || fail "config: $(cat $D/config/config.yaml)"
grep -q 'filebrowser-daily' /var/spool/cron/crontabs/root && grep -q 'filebrowser-update-check' /var/spool/cron/crontabs/root \
    && pass 'its daily job and weekly update check in root'"'"'s crontab' || fail "cron: $(cat /var/spool/cron/crontabs/root)"

echo '== its admin account'
PW=$(cat $D/admin_password)
TOKEN=$(login admin "$PW")
[ ${#PW} = 20 ] && echo "$TOKEN" | grep -q '^eyJ' && pass 'admin logs in with the page'"'"'s password (no password change left to do)' \
    || fail "admin login: $TOKEN"
LIST=$(api "$TOKEN" '/api/resources?path=/&source=Public')
echo "$LIST" | grep -q '"name":"hello.txt"' && pass 'the Public share is offered (its files listed)' || fail "listing: $(echo "$LIST" | head -c 300)"
R=$(api "$TOKEN" '/api/resources?path=/upload.txt&source=Public' -X POST --data-binary 'uploaded' -o /dev/null -w '%{http_code}')
[ "$R" = 200 ] && [ "$(cat $V/Public/upload.txt)" = uploaded ] && [ "$(stat -c '%u %g %a' $V/Public/upload.txt)" = '497 1000 664' ] \
    && pass 'a file uploaded into it: the share group can change it (497:1000, 664)' || fail "upload: $R $(ls -ln $V/Public)"
[ "$(login_code nobody-here 'not a password')" = 401 ] && pass 'an unknown user is refused' || fail 'unknown user accepted'

echo '== its site'
grep -q 'proxy_pass *http://127.0.0.1:8110' $P/_nginx/sites/60-app-filebrowser.conf 2>/dev/null && [ "$(site /health)" = '{"message":"ok"}' ] \
    && site / | grep -qi '<html' && pass "its site https://filebrowser.$DOMAIN/" || fail "site: $(ls $P/_nginx/sites; site / | head -c 300)"

echo '== its page'
page_up filebrowser
ST=$(get status)
[ "$(echo "$ST" | j '$d["running"] && $d["answering"] && $d["admin"]')" = true ] && [ "$(echo "$ST" | j '$d["version"]')" = '"2.1.0"' ] \
    && [ "$(echo "$ST" | j '$d["site"]["url"]')" = "\"https://filebrowser.$DOMAIN/\"" ] && [ "$(echo "$ST" | j '$d["listen"]')" = '"local"' ] \
    && [ "$(echo "$ST" | j '$d["folders"][0]["name"]." ".$d["folders"][0]["can"]')" = '"Public write"' ] \
    && pass 'status: running, 2.1.0, its site, only through Nginx, Public (writable)' || fail "status: $(echo "$ST" | head -c 500)"
[ "$(post password -d show=1 | j '$d["password"]')" = "\"$PW\"" ] && pass 'the page shows the admin password' || fail 'password not shown'
NEW='a new pass phrase £9'
R=$(post new_password -d confirm=1 --data-urlencode "password=$NEW")
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat $D/admin_password)" = "$NEW" ] && wait_port 8110 30 \
    && login admin "$NEW" | grep -q '^eyJ' && [ "$(login_code admin "$PW")" = 401 ] \
    && pass 'a new admin password (typed, with spaces and £): it works, the old one doesn'"'"'t' || fail "new password: $R"
[ "$(post new_password -d confirm=1 -d password=short | j '$d["ok"]')" = false ] && pass 'a too short password refused' || fail 'short password accepted'
GEN=$(post new_password -d confirm=1 | j '$d["password"]' | tr -d '"')
[ ${#GEN} = 20 ] && login admin "$GEN" | grep -q '^eyJ' && pass 'a generated admin password works' || fail "generated: $GEN"
TOKEN=$(login admin "$GEN")

echo '== folders'
mkdir -p "$V/Photos/2026" && chmod -R 777 "$V/Photos"
R=$(post save_folder -d name=Photos --data-urlencode "path=$V/Photos/")
[ "$(echo "$R" | j '$d["can"]')" = '"write"' ] && wait_port 8110 30 && grep -q 'initializing index: \[Photos\]' $D/filebrowser.log \
    && php -r '$c=json_decode(file_get_contents($argv[1]),true); exit(count($c["server"]["sources"])==2 && $c["server"]["sources"][1]["path"]===$argv[2] ? 0 : 1);' $D/config/config.yaml "$V/Photos" \
    && pass 'a folder added (Photos): FileBrowser indexes it' || fail "add folder: $R $(tail -n 5 $D/filebrowser.log)"
[ "$(post save_folder -d name=photos --data-urlencode "path=$V/Public" | j '$d["ok"]')" = false ] \
    && [ "$(post save_folder -d name=Apps --data-urlencode "path=$P" | j '$d["ok"]')" = false ] \
    && [ "$(post save_folder -d name=Etc -d path=/etc | j '$d["ok"]')" = false ] \
    && [ "$(post save_folder -d 'name=../x' --data-urlencode "path=$V/Photos" | j '$d["ok"]')" = false ] \
    && pass 'refused: a name taken, the apps'"'"' folder, a folder off the volumes, a bad name' || fail 'bad folder accepted'
R=$(post save_folder -d old_name=Photos -d 'name=Family photos' --data-urlencode "path=$V/Photos")
[ "$(echo "$R" | j '$d["ok"]')" = true ] && grep -q '"name": "Family photos"' $D/config/config.yaml && pass 'a folder renamed' || fail "rename: $R"
R=$(post remove_folder -d 'name=Family photos')
[ "$(echo "$R" | j '$d["ok"]')" = true ] && ! grep -q 'Photos' $D/config/config.yaml && [ -d "$V/Photos/2026" ] \
    && pass 'a folder removed (its files kept)' || fail "remove: $R"

echo '== on the network'
R=$(post settings -d listen=all)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && listens_beyond && [ "$(get status | j '$d["listen"]')" = '"all"' ] \
    && pass 'on the network too (0.0.0.0:8110)' || fail "listen all: $R"
post settings -d listen=local > /dev/null
! listens_beyond && [ "$(curl -s $M/health)" = '{"message":"ok"}' ] && pass 'and back to the NAS only' || fail 'listen local'
OLD=$(cat /var/run/filebrowser.pid); R=$(post restart -d confirm=1)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat /var/run/filebrowser.pid)" != "$OLD" ] && [ "$(cat $D/admin_password)" = "$GEN" ] \
    && login admin "$GEN" | grep -q '^eyJ' && pass 'restarted from the page: its admin account kept' || fail "restart: $R"

echo '== removal'
finish_app
! grep -q 'filebrowser-' /var/spool/cron/crontabs/root && [ ! -f $P/_nginx/sites/60-app-filebrowser.conf ] \
    && [ -f $D/data/filebrowser.sqlite ] && [ -f $V/Public/upload.txt ] \
    && pass 'its cron lines and site gone, its data (and the shares'"'"' files) kept' || fail 'left behind'
finish_app nginx
