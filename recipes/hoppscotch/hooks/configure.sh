#!/bin/sh
# After Hoppscotch's containers started (the Store's post_install, post_update and post_change hook, also run by
# setup.sh): brings its address up to date (prepare.sh), then sets up who can use it, and how it sends its emails
# (accounts.cjs) - see there. Until this has run after a new install, nobody can reach it: it listens on the NAS itself
# only, and its Nginx site isn't added until after this step. An update leaves its email settings as they are (they can
# also be changed in Hoppscotch). Run in the recipe's folder, with .env's variables in the environment.

HOOKS="$(dirname "$(readlink -f "$0")")"

# Waits (up to 9 minutes - its first start sets up its database) for Hoppscotch's API to answer.
#
# Returns 0 once it answers
wait_up() {
    local waited=0

    until curl -sf -m 5 -o /dev/null http://127.0.0.1:3004/backend/ping 2>/dev/null; do
        if [ ${waited} -ge 540 ]; then
            return 1
        fi

        sleep 3
        waited=$((waited + 3))
    done
}

sh "${HOOKS}/prepare.sh"

# (makes again the containers whose settings changed; the others' programs may have changed in nas/)
docker compose up -d
docker compose restart front proxy

echo 'Waiting for Hoppscotch to be ready (its first start sets up its database)'

if ! wait_up; then
    echo "Hoppscotch wasn't ready within 9 minutes (see: docker logs hoppscotch)"

    exit 1
fi

[ "${STORE_ACTION}" = update ] && SMTP_HOST=''

php -r '$settings = [];
    $keys = ["ADMIN_EMAIL", "MAIL_FROM", "SMTP_HOST", "SMTP_PORT", "SMTP_SECURITY", "SMTP_USER", "SMTP_PASSWORD"];

    foreach ($keys as $key) {
        $settings[$key] = (string)getenv($key);
    }

    echo json_encode($settings);' | docker exec -i hoppscotch node /nas/accounts.cjs
result=$?

if [ ${result} = 1 ]; then
    exit 1
fi

# It reads its email settings when it starts
if [ -n "${SMTP_HOST}" ]; then
    docker compose restart hoppscotch
    wait_up
fi

if [ ${result} = 2 ]; then
    echo "Nobody can sign in until its emails work: correct the mail server in Hoppscotch's settings in the Store"

    exit 1
fi

exit 0
