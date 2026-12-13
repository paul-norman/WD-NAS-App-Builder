# The NAS's model: read from WD's hardware record (xmldbc -g /hw_ver) when that names a model the Store knows, else from
# /usr/local/modules/files/model. A stand-in xmldbc answers with a model, with nothing, with something unknown and with
# an error, or isn't there at all. (The stand-in NAS's model file says MyCloudPR4100)
. /tbin/setup.sh
# The stand-in answers only to what the Store asks it (xmldbc -g /hw_ver)
xmldbc_says() { printf '#!/bin/sh\n[ "$1 $2" = "-g /hw_ver" ] || exit 1\n%s\n' "$1" > /usr/sbin/xmldbc; chmod +x /usr/sbin/xmldbc; }
model() { get catalogue >/dev/null; j '$d["nas"]["model"]'; }
rm -f /usr/sbin/xmldbc /usr/bin/xmldbc /usr/local/bin/xmldbc /sbin/xmldbc /bin/xmldbc

echo '== no xmldbc'
[ "$(model)" = '"MyCloudPR4100"' ] && pass "the model file is used: $(model)" || fail "no xmldbc: $(model)"

echo '== xmldbc answers with a model'
xmldbc_says "echo MyCloudPR2100"
[ "$(model)" = '"MyCloudPR2100"' ] && pass "hw_ver wins over the model file (MyCloudPR4100): $(model)" || fail "hw_ver: $(model)"
xmldbc_says "echo WDMyCloudPR4100"
[ "$(model)" = '"WDMyCloudPR4100"' ] && pass "a name with WD's prefix is used as it is: $(model)" || fail "WD prefix: $(model)"
xmldbc_says "echo MyCloudPR4100"
[ "$(model)" = '"MyCloudPR4100"' ] && pass 'the same as the model file' || fail "same: $(model)"
xmldbc_says "printf '  MyCloudPR2100  \n\n'"
[ "$(model)" = '"MyCloudPR2100"' ] && pass 'spaces and newlines around the answer are trimmed' || fail "trim: $(model)"

echo '== the case in the issue: a Mirror Gen 2 whose model file says EX2 Ultra'
echo 'MyCloudEX2Ultra' > /usr/local/modules/files/model
xmldbc_says "echo WDMyCloudMirror"
[ "$(model)" = '"WDMyCloudMirror"' ] && pass "hw_ver says WDMyCloudMirror, the model file MyCloudEX2Ultra: the Store uses $(model)" || fail "issue case: $(model)"
rm -f /usr/sbin/xmldbc; [ "$(model)" = '"MyCloudEX2Ultra"' ] && pass "without xmldbc it is the model file's, as before: $(model)" || fail "issue case, no xmldbc: $(model)"
echo 'MyCloudPR4100' > /usr/local/modules/files/model

echo '== xmldbc answers with something else: the model file is used'
for says in "echo SomeFutureModel" "echo" "true" "echo MyCloudPR2100; exit 1" "echo 'MyCloudPR2100 and more'" "echo mycloudpr2100"; do
    xmldbc_says "$says"
    [ "$(model)" = '"MyCloudPR4100"' ] && pass "[$says] -> the model file's: $(model)" || fail "[$says]: $(model)"
done
rm -f /usr/sbin/xmldbc
