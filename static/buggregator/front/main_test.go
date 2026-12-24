package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

const password = "pass phrase £9"

// start runs the front before a stand-in for Buggregator, which answers with what reached it.
func start(t *testing.T) string {
	back := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/settings" {
			io.WriteString(w, `{"version":"1","ports":{"http":8112,"proxy":8113,"smtp":1027}}`)

			return
		}

		io.WriteString(w, "auth="+r.Header.Get("Authorization")+" cookie="+r.Header.Get("Cookie")+" host="+r.Host)
	}))
	t.Cleanup(back.Close)

	target, _ := url.Parse(back.URL)
	server := httptest.NewServer(newFront(target, password, "8111"))
	t.Cleanup(server.Close)

	return server.URL
}

// ask makes a request, its address kept as it's written.
func ask(t *testing.T, method, address string, change func(*http.Request)) (int, string, *http.Response) {
	r, err := http.NewRequest(method, address, nil)

	if err != nil {
		t.Fatal(err)
	}

	if change != nil {
		change(r)
	}

	resp, err := http.DefaultTransport.RoundTrip(r)

	if err != nil {
		t.Fatal(err)
	}

	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	return resp.StatusCode, string(body), resp
}

func TestPrivate(t *testing.T) {
	base := start(t)

	for _, c := range []string{
		"GET /", "GET /sms", "GET /index.html", "HEAD /", "GET /api/events", "GET /api", "GET /api/", "DELETE /api/events",
		"GET /api/events/wait", "GET /api/sms/messages/wait", "POST /api/http-dump/x/replay", "POST /api/mocks", "POST /api/update",
		"POST /api/smtp/release/store", "GET /ws", "GET /connection/websocket", "GET /auth/sso/login", "GET /metrics",
		"POST /api/new/thing", "OPTIONS /api/events", "GET //api/events", "POST //api/mocks", "POST /x/../api/mocks", "POST /mock/../api/mocks",
		"GET /mock/%2e%2e/api/events", "GET /%61pi/events", "POST /api%2Fmocks", "GET /mock/..%2fapi/events", "POST /api/events%2Fstore",
		"POST /./api/mocks", "GET /api/1/envelope/../../events",
	} {
		method, p, _ := strings.Cut(c, " ")

		if status, body, _ := ask(t, method, base+p, nil); status != 401 {
			t.Errorf("%s: %d %s", c, status, body)
		}
	}
}

func TestOpen(t *testing.T) {
	base := start(t)

	for _, c := range []string{
		"POST /", "POST /sms", "POST /sms/twilio/shop", "POST /2010-04-01/Accounts/AC1/Messages.json", "POST /api/1/envelope/",
		"POST /api/shop/store", "POST /api/profiler/store", "OPTIONS /api/1/envelope/", "POST /api/1/integration/otlp/v1/traces",
		"GET /api/1/cron/nightly/key", "POST /v1/traces", "GET /mock/users/7", "DELETE /mock/users/7", "GET /ping/backup",
		"GET /_availability_check", "GET /locks/abc", "POST /apps/1/events", "PUT /anything", "POST /hook/a%2Fb", "GET /mock/a//b",
	} {
		method, p, _ := strings.Cut(c, " ")

		if status, body, _ := ask(t, method, base+p, nil); status != 200 {
			t.Errorf("%s: %d %s", c, status, body)
		}
	}
}

func TestLogin(t *testing.T) {
	base := start(t)
	with := func(name, word string) func(*http.Request) {
		return func(r *http.Request) { r.SetBasicAuth(name, word) }
	}

	status, body, resp := ask(t, "GET", base+"/api/events", with("admin", password))

	if status != 200 || !strings.HasPrefix(body, "auth= cookie= host=127.0.0.1") {
		t.Errorf("login: %d %s", status, body)
	}

	if len(resp.Cookies()) != 1 || !resp.Cookies()[0].HttpOnly {
		t.Fatalf("no cookie: %v", resp.Cookies())
	}

	value := resp.Cookies()[0].Value

	status, body, _ = ask(t, "GET", base+"/ws", func(r *http.Request) {
		r.Header.Set("Cookie", "a=1; "+cookieName+"="+value+"; b=2")
	})

	if status != 200 || !strings.Contains(body, "cookie=a=1; b=2 ") {
		t.Errorf("cookie: %d %s", status, body)
	}

	if status, _, _ = ask(t, "GET", base+"/ws", func(r *http.Request) { r.Header.Set("Cookie", cookieName+"=x") }); status != 401 {
		t.Errorf("wrong cookie: %d", status)
	}

	for _, word := range []string{"", "wrong", password + " "} {
		if status, _, _ = ask(t, "GET", base+"/", with("admin", word)); status != 401 {
			t.Errorf("password %q: %d", word, status)
		}
	}

	// An event's type opens the receivers, not the API
	if status, _, _ = ask(t, "GET", base+"/some/page", with("http-dump", "")); status != 200 {
		t.Errorf("http-dump: %d", status)
	}

	if status, _, _ = ask(t, "GET", base+"/api/events", with("http-dump", "")); status != 401 {
		t.Errorf("http-dump API: %d", status)
	}

	if status, _, _ = ask(t, "GET", base+"/api/events", func(r *http.Request) { r.Header.Set("X-Buggregator-Event", "sms") }); status != 401 {
		t.Errorf("event header API: %d", status)
	}
}

// A program's own login (Twilio's SDK) reaches Buggregator; the interface's never does.
func TestAuthorizationKept(t *testing.T) {
	base := start(t)

	if _, body, _ := ask(t, "POST", base+"/2010-04-01/Accounts/AC1/Messages.json", func(r *http.Request) { r.SetBasicAuth("AC1", "token") }); !strings.HasPrefix(body, "auth=Basic ") {
		t.Errorf("Twilio's login dropped: %s", body)
	}

	if _, body, _ := ask(t, "POST", base+"/", func(r *http.Request) { r.SetBasicAuth("admin", password) }); !strings.HasPrefix(body, "auth= ") {
		t.Errorf("the login passed on: %s", body)
	}
}

func TestPorts(t *testing.T) {
	_, body, _ := ask(t, "GET", start(t)+"/api/settings", func(r *http.Request) { r.SetBasicAuth("admin", password) })

	if body != `{"ports":{"http":8111,"smtp":1027},"version":"1"}` {
		t.Error(body)
	}
}
