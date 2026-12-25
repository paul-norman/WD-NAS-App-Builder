#!/bin/sh
# Pocket ID from its package (tests/common/nas.sh), with the Nginx app (tests/pocket-id/with): its first start as its own
# user, only on the NAS itself, its admin account made by the app, its site, sign-in links, an address change, backups
# and restoring one (as when moving from Docker too), a missing encryption key, a reinstall, removal
. /t/common/nas.sh pocket-id
# As WD's NAS has it: no group called nogroup - nobody's own group is the share users' (1000), which Nginx's workers
# then run as
sed -i '/^nogroup:/d' /etc/group; sed -i 's/^\(nobody:[^:]*:[0-9]*:\)[0-9]*:/\11000:/' /etc/passwd
# WD's /var is closed to other users than root (so /var/tmp is too)
chmod 700 /var
DOMAIN=nas.example.test
M=http://127.0.0.1:1411
CTL=$P/pocket-id/pocketid_ctl.sh
# The stand-in's own address on its network: requests to it come from it too, so they look like a visitor's
IP=$(hostname -i | awk '{ print $1 }')
# A request to its site through Nginx: site <host name> <path> [curl options]
site() { h=$1.$DOMAIN; p=$2; shift 2; curl -sk -m 10 --resolve "$h:443:$IP" "$@" "https://$h$p"; }
up() { [ "$(code $M/healthz)" = 204 ]; }
# Signs in with a link, through its site: signin <host name> <link> - prints who it is (their account)
signin() {
    rm -f /tmp/jar
    site "$1" /api/one-time-access-token -c /tmp/jar -o /tmp/signin.json -X POST -H 'Content-Type: application/json' -d "{\"token\":\"${2##*/}\"}"
    site "$1" /api/users/me -b /tmp/jar
}
# How many accounts it has (as the admin signed in): accounts <host name>
accounts() { site "$1" /api/admin/users -b /tmp/jar | j 'count($d["data"])'; }

echo '== first start'
install_app nginx
wait_port 443 30 && pass 'Nginx answering' || { fail "Nginx: $(tail -n 5 /tmp/start.log)"; exit 1; }
php -r '$f=$argv[1]; $s=json_decode(file_get_contents($f),true); $s["domain"]=$argv[2]; file_put_contents($f, json_encode($s));' $P/_nginx/apps.json $DOMAIN
install_app
wait_port 1411 60 && up && pass 'answering on 1411' || { fail "not answering: $(tail -n 10 /tmp/start.log; tail -n 20 $D/pocket-id.log)"; exit 1; }
PID=$(cat /var/run/pocket-id.pid)
[ "$(awk '/^Uid:/ { print $2 }' /proc/$PID/status)" = 495 ] && [ "$(stat -c '%U %a' $D/encryption_key)" = 'root 600' ] \
    && [ "$(stat -c '%U %a' $D/pocket-id.env)" = 'root 600' ] && [ "$(stat -c '%U %a' $D/data)" = 'pocketid 700' ] \
    && [ "$(stat -c '%U %a' $D/data/pocket-id.db)" = 'pocketid 600' ] && [ "$(wc -c < $D/encryption_key)" = 44 ] \
    && pass 'runs as its own user (495); its key and environment root'"'"'s, its database its own' || fail "user: $(ls -la $D $D/data)"
[ -z "$(awk 'NR > 1 { split($2, l, ":"); if (l[2] == "0583" && $4 == "0A" && l[1] != "0100007F") print }' /proc/net/tcp /proc/net/tcp6)" ] \
    && ! listening 1412 && pass 'only on the NAS itself, and the first setup'"'"'s port closed' || fail 'listening on the network'
SETUP='{"username":"evil","firstName":"Evil","email":"evil@example.test"}'
[ -f $D/admin_made ] && [ "$(site id /api/signup/setup -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$SETUP")" = 409 ] \
    && [ "$(site id /api/signup -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "$SETUP")" != 200 ] \
    && pass 'its admin account is made: a visitor can'"'"'t set it up, or sign up' || fail 'first setup open to visitors'
grep -q 'pocket-id-daily' /var/spool/cron/crontabs/root && grep -q 'pocket-id-update-check' /var/spool/cron/crontabs/root \
    && pass 'its daily job and weekly update check in root'"'"'s crontab' || fail "cron: $(cat /var/spool/cron/crontabs/root)"

echo '== its site'
[ "$(site id /.well-known/openid-configuration | j '$d["issuer"]')" = "\"https://id.$DOMAIN\"" ] && site id / -L | grep -qi '<html' \
    && pass "https://id.$DOMAIN: its pages, and its OpenID Connect address" || fail "site: $(site id /.well-known/openid-configuration | head -c 300)"

echo '== its page'
page_up pocket-id
ST=$(get status)
VERSION=$(sed -n 's/^Version:[[:space:]]*//p' $P/pocket-id/apkg.rc | sed 's/-[0-9]*$//')
[ "$(echo "$ST" | j '$d["running"] && $d["answering"] && $d["has_key"] && !$d["restart_needed"]')" = true ] \
    && [ "$(echo "$ST" | j '$d["version"]')" = "\"$VERSION\"" ] && [ "$(echo "$ST" | j '$d["site"]["url"]')" = "\"https://id.$DOMAIN/\"" ] \
    && pass "status: running, $VERSION, its site" || fail "status: $(echo "$ST" | head -c 500)"
[ "$(post key -d show=1 | j '$d["key"]')" = "\"$(cat $D/encryption_key)\"" ] && pass 'the page shows the encryption key' || fail 'key not shown'

echo '== sign-in links'
LINK=$(post link -d user=admin | j '$d["link"]' | tr -d '"')
ME=$(signin id "$LINK")
case "$LINK" in "https://id.$DOMAIN/lc/"*) ok=1 ;; *) ok=0 ;; esac
[ $ok = 1 ] && [ "$(echo "$ME" | j '$d["username"]." ".($d["isAdmin"]?"admin":"")')" = '"admin admin"' ] \
    && pass 'a link signs in as admin, an administrator' || fail "link: $LINK $(cat /tmp/signin.json) $ME"
[ "$IP" != 127.0.0.1 ] && site id /api/audit-logs -b /tmp/jar | grep -q "\"ipAddress\":\"$IP\"" \
    && pass 'its audit log has the visitor'"'"'s own address, not Nginx'"'"'s' || fail "audit log ($IP): $(site id /api/audit-logs -b /tmp/jar | head -c 400)"
[ "$(site id /api/one-time-access-token -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d "{\"token\":\"${LINK##*/}\"}")" != 200 ] \
    && pass 'a link works only once' || fail 'link used twice'
post link -d user=nobody-here | grep -q 'user not found' && [ "$(post link --data-urlencode 'user=--help' | j '$d["ok"]')" = false ] \
    && [ "$(post link -d user= | j '$d["ok"]')" = false ] && pass 'no link for an unknown user, an option or nobody' || fail 'bad user accepted'

echo '== backups'
signin id "$(post link -d user=admin | j '$d["link"]' | tr -d '"')" > /dev/null
mkdir -p $V/Public/Backups
post backup_settings -d dir=/etc -d keep=7 | grep -q "NAS's volumes" && post backup_settings -d dir=$V/Public/Backups -d keep=0 | grep -q 'between 1 and 365' \
    && post backup_settings -d dir=$V/Public/missing/deeper -d keep=7 | grep -q 'No such folder' && pass "refused: a folder off the NAS's volumes, 0 to keep, a folder with no parent" || fail 'backup checks'
post backup_settings -d dir=$V/Public/Backups/PocketID -d keep=2 > /dev/null

for i in 1 2 3; do post backup_now -d confirm=1 > /tmp/b$i.json; sleep 1.2; done
F=$(ls -t $V/Public/Backups/PocketID/*.zip 2>/dev/null | head -n 1)
[ "$(ls -A $V/Public/Backups/PocketID | wc -l)" = 2 ] && [ "$(stat -c '%U %a' "$F")" = 'root 600' ] && ! grep -q "$(cat $D/encryption_key)" "$F" \
    && [ "$(get status | j 'count($d["backups"])')" = 2 ] && pass "backups where the page says, 2 kept of 3 made, root's only, without the key" || fail "backups: $(cat /tmp/b3.json) $(ls -la $V/Public/Backups/PocketID)"

echo '== restoring'
cp "$F" /tmp/one.zip
site id /api/admin/users -b /tmp/jar -o /tmp/new.json -X POST -H 'Content-Type: application/json' -d '{"username":"jo","email":"jo@example.test","firstName":"Jo","lastName":"","displayName":"Jo","isAdmin":false}'
BEFORE=$(accounts id)
sh $CTL restore /tmp/one.zip > /tmp/restore.log 2>&1; RC=$?
signin id "$(sh $CTL link admin)" > /dev/null
[ "$BEFORE" = 2 ] && [ $RC = 0 ] && up && [ "$(accounts id)" = 1 ] && [ ! -f $D/restoring.zip ] && pass 'a backup restored: the account added after it is gone' \
    || fail "restore: $BEFORE accounts before, $(cat /tmp/new.json) $(cat /tmp/restore.log)"
echo nonsense > /tmp/bad.zip
! sh $CTL restore /tmp/bad.zip > /dev/null 2>&1 && up && pass 'a file that isn'"'"'t a backup refused, still running' || fail 'bad backup'
# As the README's steps for moving from Docker: its key, and an export restored without any data there
sh $CTL stop > /dev/null; mv $D/data $D/data.old
sh $CTL restore /tmp/one.zip > /tmp/restore.log 2>&1 && up && signin id "$(sh $CTL link admin)" | grep -q '"username":"admin"' \
    && pass 'an export restored with no data there (moving from Docker)' || fail "move: $(cat /tmp/restore.log)"

echo '== its encryption key'
KEY=$(cat $D/encryption_key); sh $CTL stop > /dev/null; mv $D/encryption_key /tmp/key
! sh $CTL start > /tmp/nokey.log 2>&1 && grep -q 'encryption key is missing' /tmp/nokey.log && [ ! -f $D/encryption_key ] \
    && pass 'missing: not replaced with a new one (which couldn'"'"'t read its data), and it says so' || fail "no key: $(cat /tmp/nokey.log)"
mv /tmp/key $D/encryption_key; sh $CTL start > /dev/null 2>&1; up && pass '...and starts once it'"'"'s back' || fail 'not started'

echo '== another address'
cp $P/_nginx/apps.json /tmp/apps.json; echo '{"apps":null}' > $P/_nginx/apps.json
sh $CTL restart > /dev/null 2>&1; up && grep -q "^APP_URL='https://id.$DOMAIN'" $D/pocket-id.env \
    && pass 'with the Nginx app'"'"'s settings damaged, it keeps its last address' || fail "damaged: $(grep APP_URL $D/pocket-id.env)"
cp /tmp/apps.json $P/_nginx/apps.json
# Renamed as the Nginx app's page does it
php -r 'require $argv[1]; $s=sites_load($argv[2]); foreach ($s["apps"] as $i => $a) { if ($a["name"]==="id") { $s["apps"][$i]["name"]="login"; } } exit(sites_save($argv[2], $s) ? 0 : 1);' $P/nginx/lib/sites.php $P/_nginx
sh $CTL nginx > /dev/null 2>&1; sleep 1
[ "$(get status | j '$d["restart_needed"]')" = true ] && [ "$(get status | j '$d["old_url"]')" = "\"https://id.$DOMAIN\"" ] \
    && pass 'the page says that its address has changed' || fail "changed: $(get status | head -c 400)"
LINK=$(post link -d user=admin | j '$d["link"]' | tr -d '"')
signin login "$LINK" | grep -q '"username":"admin"' && [ "$(site login /.well-known/openid-configuration | j '$d["issuer"]')" = "\"https://login.$DOMAIN\"" ] \
    && pass "a link restarts it at its new address (https://login.$DOMAIN)" || fail "new address: $LINK"
OLD=$(cat /var/run/pocket-id.pid); R=$(post restart -d confirm=1)
[ "$(echo "$R" | j '$d["ok"]')" = true ] && [ "$(cat /var/run/pocket-id.pid)" != "$OLD" ] && up && pass 'restarted from the page' || fail "restart: $R"

echo '== a reinstall'
for s in stop clean preinst remove; do sh $P/pocket-id/$s.sh $P/pocket-id > /dev/null 2>&1; done
install_app; sleep 1
up && [ "$(cat $D/encryption_key)" = "$KEY" ] && signin login "$(sh $CTL link admin)" | grep -q '"username":"admin"' \
    && pass 'its data, key and address kept' || fail "reinstall: $(tail -n 5 /tmp/start.log)"

echo '== removal'
finish_app
! grep -q 'pocket-id-' /var/spool/cron/crontabs/root && [ -z "$(ls $P/_nginx/sites | grep -E 'app-(id|login)\.conf')" ] && ! pgrep -f binaries/pocket-id > /dev/null \
    && [ -f $D/data/pocket-id.db ] && [ -f $D/encryption_key ] && pass 'its cron lines, site and program gone, its data kept' || fail 'left behind'
finish_app nginx
