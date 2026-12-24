#!/bin/sh
# Before Hoppscotch's containers start (the Store's pre_install and pre_update hook, also run by configure.sh and
# setup.sh): puts the files they use in nas/, and writes site.env - its address, which is the Nginx app's site for it
# (as the Store names it, or https://hoppscotch.<domain> before the Store has added it), and the NAS's own addresses,
# which its request proxy refuses. Run in the recipe's folder.

HOOKS="$(dirname "$(readlink -f "$0")")"
APPS_PATH="$(dirname "$(pwd)")"
SITES="${APPS_PATH}/nginx/lib/sites.php"
url=''

# The NAS's own addresses, from the kernel (whatever commands its firmware has).
#
# Prints them, one a line
own_addresses() {
    awk '/\|--/ { address = $2 } /host LOCAL/ { print address }' /proc/net/fib_trie
    sed -n 's/^\([0-9a-f]\{32\}\) .*/\1/p' /proc/net/if_inet6 2>/dev/null | sed 's/..../&:/g; s/:$//'
}

mkdir -p nas
chmod 755 nas

for file in Caddyfile proxy.mjs accounts.cjs; do
    cmp -s "${HOOKS}/${file}" "nas/${file}" || cp "${HOOKS}/${file}" "nas/${file}"
    chmod 644 "nas/${file}"
done

if [ -f "${SITES}" ] && [ -d "${APPS_PATH}/_nginx" ]; then
    url="$(php "${SITES}" url "${APPS_PATH}/_nginx" hoppscotch 2>/dev/null)"

    # (not added yet: its usual address, from the Nginx app's domain)
    if [ -z "${url}" ]; then
        domain="$(php -r 'require $argv[1]; $s = sites_load($argv[2]); echo $s["domain"];' "${SITES}" \
            "${APPS_PATH}/_nginx" 2>/dev/null)"
        [ -n "${domain}" ] && url="https://hoppscotch.${domain}/"
    fi
fi

url="${url%/}"

if [ -z "${url}" ]; then
    url='http://127.0.0.1:3004'
    echo "The Nginx app has no domain yet: set one on its page, then save Hoppscotch's settings in the Store"
fi

addresses="$(own_addresses | sort -u | tr '\n' ' ')"
websocket="ws${url#http}"

cat > site.env.new <<END
VITE_BASE_URL=${url}
VITE_SHORTCODE_BASE_URL=${url}
VITE_ADMIN_URL=${url}/admin
VITE_BACKEND_GQL_URL=${url}/backend/graphql
VITE_BACKEND_WS_URL=${websocket}/backend/graphql
VITE_BACKEND_API_URL=${url}/backend/v1
WHITELISTED_ORIGINS=${url},app://localhost_3200,app://hoppscotch
PROXY_APP_URL=${url}/proxy
SITE_URL=${url}
NAS_ADDRESSES=${addresses% }
END

if cmp -s site.env.new site.env; then
    rm -f site.env.new
else
    mv -f site.env.new site.env
    echo "Hoppscotch's address: ${url}"
fi

chmod 644 site.env

exit 0
