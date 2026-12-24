// Hoppscotch's request proxy, for its "Proxy" interceptor: sends the requests a browser may not send by itself (CORS).
// In place of Hoppscotch's own Proxyscotch, which works for anyone who can reach it (it only checks the Origin header,
// which programs can make up): this one asks Hoppscotch whether whoever is asking is signed in, only answers
// Hoppscotch's own pages, and never connects to the NAS itself or the recipe's other containers - unless ALLOW_NAS.
// It speaks Proxyscotch's format. Run by compose.yaml's proxy service (Node, from Hoppscotch's image; nothing else to
// install), behind the front service, which passes it /proxy.
//
// Its environment:
//     SITE_URL       Hoppscotch's address (e.g. https://hoppscotch.example.com)
//     BACKEND_URL    Hoppscotch's API, in its container
//     NAS_ADDRESSES  The NAS's own addresses, separated by spaces
//     ALLOW_NAS      true: requests may go to those too

import crypto from 'node:crypto';
import dns    from 'node:dns';
import http   from 'node:http';
import https  from 'node:https';
import net    from 'node:net';
import os     from 'node:os';
import zlib   from 'node:zlib';

const PORT          = 9159;
const SITE_URL      = new URL(process.env.SITE_URL || 'http://127.0.0.1').origin;
const BACKEND_URL   = process.env.BACKEND_URL || 'http://hoppscotch:8080';
const ALLOW_NAS     = process.env.ALLOW_NAS === 'true';
const MAX_BYTES     = 50 * 1024 * 1024;
const MAX_REDIRECTS = 10;
const TIMEOUT       = 60000;
// How long an answer about who is signed in is kept (each request would ask again, and Hoppscotch limits how often)
const SESSION_TIME = 60000;
// Headers about one connection, or that are worked out again for the request sent on
const NOT_PASSED = ['connection', 'content-length', 'host', 'keep-alive', 'proxy-authorization', 'proxy-connection',
    'te', 'trailer', 'transfer-encoding', 'upgrade'];

const sessions = new Map();
const refused  = new net.BlockList();
const nas      = new net.BlockList();

// This machine, "this network", link-local (cloud metadata), multicast and reserved addresses
refused.addSubnet('0.0.0.0', 8, 'ipv4');
refused.addSubnet('127.0.0.0', 8, 'ipv4');
refused.addSubnet('169.254.0.0', 16, 'ipv4');
refused.addSubnet('224.0.0.0', 3, 'ipv4');
refused.addSubnet('::', 127, 'ipv6');
refused.addSubnet('fe80::', 10, 'ipv6');
refused.addSubnet('ff00::', 8, 'ipv6');

// The recipe's own containers (and Docker's address for the NAS on their network)
for (const address of Object.values(os.networkInterfaces()).flat()) {
    refused.addSubnet(address.address, Number(address.cidr.split('/')[1]), address.family.toLowerCase());
}

const nasAddresses = (process.env.NAS_ADDRESSES || '').split(/\s+/).filter((item) => net.isIP(item));

for (const address of nasAddresses) {
    nas.addAddress(address, net.isIPv6(address) ? 'ipv6' : 'ipv4');
}

/**
 * An error to show the user, in place of the answer to their request.
 */
class ProxyError extends Error {
    /**
     * @param {number} status  The HTTP status it's shown with
     * @param {string} message What went wrong
     */
    constructor(status, message) {
        super(message);
        this.status = status;
    }
}

/**
 * Refuses the addresses requests may not go to.
 *
 * @param {string} address An IP address
 *
 * @return {void}
 *
 * @throws {ProxyError} If it's one of them
 */
function checkAddress(address) {
    // (an IPv4 address written as an IPv6 one, ::ffff:127.0.0.1, is checked as the IPv4 one by BlockList itself)
    const family = net.isIPv6(address) ? 'ipv6' : 'ipv4';

    if (refused.check(address, family)) {
        throw new ProxyError(403, `The NAS's proxy doesn't send requests to ${address}`);
    }

    if (!ALLOW_NAS && !nasAddresses.length) {
        throw new ProxyError(503, "The NAS's proxy doesn't know the NAS's addresses, which it must refuse: save the "
            + "recipe's settings in the Store again");
    }

    if (!ALLOW_NAS && nas.check(address, family)) {
        throw new ProxyError(403, `The NAS's proxy doesn't send requests to the NAS itself (${address}): the recipe's `
            + 'settings in the Store can allow it');
    }
}

/**
 * Looks a host name up for a connection, checking the addresses it has: the connection is made to those very ones, so
 * a name can't answer differently the second time.
 *
 * @param {string}   host     The name
 * @param {Object}   options  Node's options
 * @param {Function} callback Given the error, or the addresses
 *
 * @return {void}
 */
function lookup(host, options, callback) {
    dns.lookup(host, { ...options, all: true }, (error, addresses) => {
        if (error) {
            callback(error);

            return;
        }

        try {
            addresses.forEach((item) => checkAddress(item.address));
        } catch (refusal) {
            callback(refusal);

            return;
        }

        if (options.all) {
            callback(null, addresses);
        } else {
            callback(null, addresses[0].address, addresses[0].family);
        }
    });
}

/**
 * Reads a stream to its end.
 *
 * @param {import('node:stream').Readable} stream The stream
 *
 * @return {Promise<Buffer>} What it held
 *
 * @throws {ProxyError} If it's too large
 */
async function readAll(stream) {
    const chunks = [];
    let size     = 0;

    for await (const chunk of stream) {
        size += chunk.length;

        if (size > MAX_BYTES) {
            stream.destroy();

            throw new ProxyError(413, `Too large for the NAS's proxy (over ${MAX_BYTES / 1024 / 1024}MB)`);
        }

        chunks.push(chunk);
    }

    return Buffer.concat(chunks);
}

/**
 * Whether a request comes from someone signed in to Hoppscotch.
 *
 * @param {string} cookies The request's cookies
 *
 * @return {Promise<boolean>} Whether Hoppscotch knows them
 */
async function signedIn(cookies) {
    const token = (cookies || '').split(';').map((item) => item.trim())
        .find((item) => item.startsWith('access_token='));

    if (!token) {
        return false;
    }

    const key = crypto.createHash('sha256').update(token).digest('hex');
    const now = Date.now();

    for (const [other, until] of sessions) {
        if (until < now) {
            sessions.delete(other);
        }
    }

    if (sessions.has(key)) {
        return true;
    }

    const response = await fetch(`${BACKEND_URL}/v1/auth/verify-token`, {
        headers: { cookie: token },
        signal: AbortSignal.timeout(10000)
    });

    if (response.ok) {
        sessions.set(key, now + SESSION_TIME);
    }

    return response.ok;
}

/**
 * Reads what to send, in Proxyscotch's format: JSON, or a form with that JSON in one of its parts and the form to send
 * on in the others.
 *
 * @param {http.IncomingMessage} request The request from Hoppscotch's page
 *
 * @return {Promise<Object>} The url, method, headers and body (a Buffer) to send
 *
 * @throws {ProxyError} If it can't be understood
 */
async function readRequest(request) {
    const type = request.headers['content-type'] || '';
    const body = await readAll(request);
    let details;
    let content     = null;
    let contentType = null;

    try {
        if (type.startsWith('multipart/form-data')) {
            const key  = request.headers['multipart-part-key'] || 'proxyRequestData';
            const form = await new Response(body, { headers: { 'content-type': type } }).formData();

            details = JSON.parse(form.get(key));
            form.delete(key);

            const encoded = new Response(form);

            contentType = encoded.headers.get('content-type');
            content = Buffer.from(await encoded.arrayBuffer());
        } else {
            details = JSON.parse(body.toString());
        }
    } catch {
        throw new ProxyError(400, "The NAS's proxy couldn't read the request");
    }

    const headers = {};

    for (const [name, value] of Object.entries(details.headers || {})) {
        if (!NOT_PASSED.includes(name.toLowerCase())) {
            headers[name.toLowerCase()] = String(value);
        }
    }

    if (contentType) {
        headers['content-type'] = contentType;
    } else if (typeof details.data === 'string' && details.data !== '') {
        content = Buffer.from(details.data);
    }

    if (details.auth && details.auth.username && details.auth.password) {
        const login = `${details.auth.username}:${details.auth.password}`;

        headers.authorization = `Basic ${Buffer.from(login).toString('base64')}`;
    }

    headers['user-agent'] = headers['user-agent'] || 'Hoppscotch';
    // (what's decoded here, whatever was asked for: the page is given the content itself)
    headers['accept-encoding'] = 'gzip, deflate, br';

    let url;

    try {
        url = new URL(details.url);
    } catch {
        throw new ProxyError(400, `Not an address: ${details.url}`);
    }

    for (const [name, value] of Object.entries(details.params || {})) {
        url.searchParams.set(name, value);
    }

    return { url, method: String(details.method || 'GET').toUpperCase(), headers, content };
}

/**
 * Sends a request, without following redirects.
 *
 * @param {Object} outgoing What to send, from readRequest()
 *
 * @return {Promise<Object>} The answer's status, statusText, headers and body
 */
async function send(outgoing) {
    const { url, method, content } = outgoing;
    const headers                  = { ...outgoing.headers };

    if (!['http:', 'https:'].includes(url.protocol)) {
        throw new ProxyError(400, `The NAS's proxy only sends http and https requests, not ${url.protocol}`);
    }

    const host = url.hostname.replace(/^\[|\]$/g, '');

    // (names are checked when they're looked up: an address isn't)
    if (net.isIP(host)) {
        checkAddress(host);
    }

    if (content) {
        headers['content-length'] = content.length;
    }

    const response    = await new Promise((resolve, reject) => {
        const request = (url.protocol === 'https:' ? https : http).request(url, {
            method,
            headers,
            lookup,
            signal: AbortSignal.timeout(TIMEOUT)
        }, resolve);

        request.on('error', reject);
        request.end(content || undefined);
    });

    let body       = await readAll(response);
    const encoding = (response.headers['content-encoding'] || '').toLowerCase();
    const decoders = {
        gzip: zlib.gunzipSync,
        'x-gzip': zlib.gunzipSync,
        deflate: zlib.inflateSync,
        br: zlib.brotliDecompressSync
    };

    if (body.length && decoders[encoding]) {
        try {
            body = decoders[encoding](body, { maxOutputLength: MAX_BYTES });
            delete response.headers['content-encoding'];
            delete response.headers['content-length'];
        } catch (error) {
            throw new ProxyError(502, `The answer couldn't be unpacked (${encoding}): ${error.message}`);
        }
    }

    return { status: response.statusCode, statusText: response.statusMessage, headers: response.headers, body };
}

/**
 * Sends a request, following redirects (each address checked like the first).
 *
 * @param {Object} outgoing What to send, from readRequest()
 *
 * @return {Promise<Object>} The last answer, from send()
 */
async function sendFollowing(outgoing) {
    let next = outgoing;

    for (let redirects = 0; redirects <= MAX_REDIRECTS; redirects++) {
        const answer = await send(next);

        if (![301, 302, 303, 307, 308].includes(answer.status) || !answer.headers.location) {
            return answer;
        }

        const url               = new URL(answer.headers.location, next.url);
        const headers           = { ...next.headers };
        let { method, content } = next;

        if (![307, 308].includes(answer.status) && !['GET', 'HEAD'].includes(method)) {
            method = 'GET';
            content = null;
            delete headers['content-type'];
        }

        // (another site isn't given this one's logins)
        if (url.origin !== next.url.origin) {
            delete headers.authorization;
            delete headers.cookie;
        }

        next = { url, method, headers, content };
    }

    throw new ProxyError(502, `Over ${MAX_REDIRECTS} redirects`);
}

/**
 * Answers Hoppscotch's page, in Proxyscotch's format.
 *
 * @param {http.ServerResponse} response The response to it
 * @param {Object}              answer   The answer to give, as from send()
 *
 * @return {void}
 */
function reply(response, answer) {
    const headers = {};

    for (const [name, value] of Object.entries(answer.headers)) {
        headers[name] = Array.isArray(value) ? value.join(', ') : String(value);
    }

    response.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    response.end(JSON.stringify({
        success: true,
        isBinary: true,
        status: answer.status,
        statusText: answer.statusText || '',
        headers,
        data: answer.body.toString('base64').replace(/=+$/, '')
    }));
}

const server = http.createServer(async (request, response) => {
    try {
        if (request.method !== 'POST') {
            response.writeHead(405).end();

            return;
        }

        if (request.headers.origin !== SITE_URL) {
            throw new ProxyError(403, `The NAS's proxy only answers ${SITE_URL}`);
        }

        if (!await signedIn(request.headers.cookie)) {
            throw new ProxyError(401, "Sign in to Hoppscotch to use the NAS's proxy (or load the page again)");
        }

        reply(response, await sendFollowing(await readRequest(request)));
    } catch (error) {
        // As an answer to the request, which the page shows: Hoppscotch only says "failed" for the proxy's own errors
        const known   = error instanceof ProxyError;
        const message = known ? error.message : `The request failed: ${error.message || error.code || error}`;

        reply(response, {
            status: known ? error.status : 502,
            statusText: 'From the proxy on the NAS',
            headers: { 'content-type': 'application/json', 'x-nas-proxy': 'error' },
            body: Buffer.from(JSON.stringify({ proxy_error: message }))
        });
    }
});

server.listen(PORT, () => {
    console.log(`Listening on ${PORT} for ${SITE_URL} (the NAS itself: ${ALLOW_NAS ? 'allowed' : 'refused'})`);
});
process.on('SIGTERM', () => process.exit(0));
