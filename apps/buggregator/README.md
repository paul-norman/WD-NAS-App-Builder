# Buggregator App

[Buggregator](https://github.com/buggregator/server) catches what programs send while they're being developed, and shows it in a web browser - nothing is delivered: **SMS messages** *(through Twilio's API, or in the formats of about 40 other providers)*, emails, errors and traces *(Sentry, OpenTelemetry)*, dumps *(Symfony's VarDumper, Ray)*, logs *(Monolog)*, profiles *(XHProf)* and any HTTP request. It also has a mock server *(made-up answers for your programs' calls)*, and an API for automatic tests *(wait for a message, take the code out of it)*. It runs natively on the NAS *(no Docker)*. The [Mailpit app](../mailpit/README.md) does more with emails, and only them.

- Its interface is at `https://buggregator.<domain>` through the [Nginx app](../nginx/README.md), if installed *(added automatically)*, and at `http://<nas-ip>:8111` on the local network, over plain HTTP.
- **Logging in**: Buggregator has no login of its own, and what it catches is private *(one-time codes, password reset links)*. So the app puts one in front of it: `admin`, and the password on its management page. Its interface and its API ask for it. The addresses programs send to don't, so anyone who can reach them can add events, but not see any.
- **On the NAS**, it runs as its own user *(`buggregator`, ID 496)*. Without its login it only listens on the NAS itself *(`127.0.0.1:8112`)*, and so does its HTTP proxy *(`127.0.0.1:8113`: on the network, anyone could reach the NAS's own services through it)*.
- **Requests it makes itself** *(sending a captured request again, mock answers that come from another server, OpenAPI imports)* only go to the internet by default. A setting on the page allows the NAS and the local network too - e.g. to send a webhook again to a program on your computer.
- **How much it keeps**: 30 days, and 512 MB, by default. The oldest events go first; those marked as favourites stay.
- **For the Intel models**: Buggregator has no release for the ARM models' 32-bit processors.
- Buggregator's own update check is off: updates come with new versions of the app, and the NAS shows an alert when a new release is out *(checked weekly)*.

## Where programs send

| What | Where | Notes |
|---|---|---|
| SMS, as Twilio | `http://<nas-ip>:8111` in place of `https://api.twilio.com` | Any account and token. Answers as Twilio does, with its errors for a missing sender, recipient or text |
| SMS, other providers | `http://<nas-ip>:8111/sms/<provider>` *(e.g. `vonage`, `plivo`)*, or `/sms` to recognise it from its fields | The provider's fields, as a form or JSON. The answer isn't the provider's own, so its SDK may not accept it |
| Emails | SMTP on `<nas-ip>:1027` | No encryption; any user name and password |
| Sentry | `http://sentry@<nas-ip>:8111/1` as the DSN | |
| OpenTelemetry | `http://<nas-ip>:8111/v1/traces`, `/v1/logs` and `/v1/metrics` | Over HTTP; not gRPC |
| Any HTTP request | `http://http-dump@<nas-ip>:8111/<any path>` | |
| Mock answers | `http://<nas-ip>:8111/mock/<path>` | The rules are made in its interface |
| VarDumper, Monolog | `<nas-ip>:9912`, `<nas-ip>:9913` | |

Everything over HTTP also works at `https://buggregator.<domain>`, which programs that insist on HTTPS need - e.g. Symfony's Twilio notifier *(write the `+` of the number as `%2B`)*:

```dotenv
TWILIO_DSN=twilio://ACtest:token@buggregator.example.com?from=%2B15550001111
```

With Twilio's PHP SDK, an HTTP client that changes the address:

```php
use Twilio\AuthStrategy\AuthStrategy;
use Twilio\Http\CurlClient;
use Twilio\Rest\Client;

class BuggregatorClient extends CurlClient
{
    public function options(string $method, string $url, array $params = [], array $data = [], array $headers = [], ?string $user = null, ?string $password = null, ?int $timeout = null, ?AuthStrategy $authStrategy = null): array
    {
        $url = str_replace('https://api.twilio.com', 'http://<nas-ip>:8111', $url);

        return parent::options($method, $url, $params, $data, $headers, $user, $password, $timeout, $authStrategy);
    }
}

$twilio = new Client('ACtest', 'token', null, null, new BuggregatorClient());
```

## Automatic tests

With the page's user name and password, a test can wait for a message and take the code out of it:

```bash
# Waits up to 10 seconds for an SMS to this number
curl -u "admin:$PASSWORD" 'http://<nas-ip>:8111/api/sms/messages/wait?to=15550002222&timeout=10s'
# The codes in it (4 to 8 digits)
curl -u "admin:$PASSWORD" 'http://<nas-ip>:8111/api/sms/message/<uuid>/codes'
# Starts afresh: removes every event
curl -u "admin:$PASSWORD" -X DELETE 'http://<nas-ip>:8111/api/events'
```

## Its other settings

Its data is kept next to the app, e.g. `/mnt/HD/HD_a2/Nas_Prog/_buggregator`, and survives reinstalls and removal: `settings` and `password` *(root only)*, `data/` *(its database and attachments)* and `buggregator.log` *(kept under 5MB)*.

A `buggregator.yaml` put there is read too *(restart it on the page)*, for what the page doesn't have: webhooks, mock rules, projects, passing an email on to a real address... - see [Buggregator's example](https://github.com/buggregator/server/blob/master/buggregator.yaml.example). The app's own settings *(its addresses, retention, where its requests may go)* win over the file's.

## Management page

Buggregator's page in the NAS dashboard *(Apps → Buggregator)* shows whether it's running, its version and addresses, and where programs send; sends a test SMS; shows, copies or changes the password; keeps it to the NAS itself and the Nginx app; sets how much it keeps, and whether its own requests may go to the local network; restarts it; and shows its log. Only NAS admins can use the page *(see [Management pages](../README.md#management-pages))*.

## Building the Buggregator app

From the project root directory:

```bash
./build.sh buggregator
```

This first runs `static/buggregator` *(once per version)*, which downloads Buggregator's official release *(checked against the SHA256 pinned there)*, and builds and tests the login in front of it *([`front/`](../../static/buggregator/front/main.go), in Go)*. The login only lets the addresses it knows under `/api/` through without the password, so a new kind of event that sends there needs adding to it. The WD bin files will be created in `packages/buggregator/`. Tests: [`tests/buggregator`](../../tests/buggregator/test_app.sh).

If you don't have docker installed, see the [guide](../../docker/README.md) in the `docker` directory. If you're on Windows 10 or 11, see the [Windows guide](../../docker/WINDOWS.md) for WSL / docker installation.
