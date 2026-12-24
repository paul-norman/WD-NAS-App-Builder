// buggregator_front runs Buggregator behind a login. Buggregator has none of its own, and what it catches is private
// (one-time codes, password reset links, whole emails), but the programs being tested must reach it without one. So:
//   - the addresses programs send to (SMS, Sentry, OpenTelemetry, HTTP dumps, mocks...) are passed on as they are
//   - everything else (its interface, its API, its WebSocket) needs the user name and password from the app's page -
//     an address under /api/ that isn't a known receiver is refused, so that a new one is private until it's added here
//
// Started by root as the app's own user (see main), it starts Buggregator itself, on the NAS only, and stops with it:
//
//	buggregator_front <uid> <gid> <listen address> <Buggregator's address> <buggregator> [its arguments...]
//
// The password is in BUGGREGATOR_PASSWORD (not passed on to Buggregator).
package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	userName    = "admin"
	cookieName  = "buggregator_login"
	passwordEnv = "BUGGREGATOR_PASSWORD"
)

// eventTypes are the names Buggregator takes from an address's user name (e.g. http://http-dump@nas:8111): a request
// with one is a program's, whatever its method.
var eventTypes = map[string]bool{
	"sentry": true, "ray": true, "var-dump": true, "inspector": true, "monolog": true, "smtp": true, "sms": true,
	"csp": true, "html": true, "broadcast": true, "http-dump": true, "http-dumps": true, "profiler": true,
	"xdebug-trace": true, "genai": true,
}

// receivers are the only addresses under /api/ that programs send to: Sentry's SDKs, its OpenTelemetry addresses, its
// cron check-ins, and the profiler.
var receivers = regexp.MustCompile(
	`^/api/[^/]+/(envelope|store|integration/otlp/v1/(traces|logs|metrics)|cron/[^/]+/[^/]+)/?$`)

// under reports whether p is the folder dir or something in it.
func under(p, dir string) bool {
	return p == dir || strings.HasPrefix(p, dir+"/")
}

// private reports whether a request needs the login.
func private(r *http.Request) bool {
	p := r.URL.Path
	clean := path.Clean("/" + p)

	// An address written in an unusual way (//api, /x/../api, an encoded slash) could be read differently by
	// Buggregator: it's private if either reading is, and then never a receiver
	for _, reading := range []string{p, clean} {
		if under(reading, "/api") {
			usual := r.URL.RawPath == "" && (p == clean || p == clean+"/")

			return !usual || !receivers.MatchString(p)
		}

		if under(reading, "/auth") || under(reading, "/connection") || under(reading, "/ws") || under(reading, "/metrics") {
			return true
		}
	}

	// Mock answers (any method), monitoring pings, and Ray's own questions
	if under(p, "/mock") || under(p, "/ping") || under(p, "/locks") || p == "/_availability_check" {
		return false
	}

	// Its interface's files are only ever read: anything sent is an event
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		return false
	}

	if r.Header.Get("X-Buggregator-Event") != "" {
		return false
	}

	name, _, ok := r.BasicAuth()

	return !ok || !eventTypes[name]
}

// front is the login in front of Buggregator.
type front struct {
	password string
	token    string
	port     string
	proxy    *httputil.ReverseProxy
}

// newFront makes the login in front of Buggregator at target; port is the one programs reach it on.
func newFront(target *url.URL, password, port string) *front {
	mac := hmac.New(sha256.New, []byte(password))
	mac.Write([]byte("buggregator login"))

	f := &front{password: password, token: hex.EncodeToString(mac.Sum(nil)), port: port}
	f.proxy = &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(target)
			pr.Out.Host = pr.In.Host

			// Rewrite drops these: put back, as a captured request is shown with what its sender (or Nginx) gave
			for _, name := range []string{"Forwarded", "X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto"} {
				if values, ok := pr.In.Header[name]; ok {
					pr.Out.Header[name] = values
				}
			}
		},
		ModifyResponse: f.fixPorts,
		FlushInterval:  -1,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			http.Error(w, "Buggregator isn't answering", http.StatusBadGateway)
		},
	}

	return f
}

// fixPorts corrects the ports in Buggregator's settings, which its setup instructions show: this one, not the one it
// listens on behind it - and not its HTTP proxy's, which only the NAS itself can reach.
func (f *front) fixPorts(resp *http.Response) error {
	if resp.Request.URL.Path != "/api/settings" || resp.StatusCode != http.StatusOK || resp.Header.Get("Content-Encoding") != "" {
		return nil
	}

	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()

	if err != nil {
		return err
	}

	var settings map[string]json.RawMessage
	var ports map[string]json.RawMessage

	if json.Unmarshal(body, &settings) == nil && json.Unmarshal(settings["ports"], &ports) == nil && ports != nil {
		ports["http"] = json.RawMessage(f.port)
		delete(ports, "proxy")
		settings["ports"], _ = json.Marshal(ports)
		body, _ = json.Marshal(settings)
	}

	resp.Body = io.NopCloser(bytes.NewReader(body))
	resp.ContentLength = int64(len(body))
	resp.Header.Set("Content-Length", strconv.Itoa(len(body)))

	return nil
}

// same compares two secrets without showing how much of them matched.
func same(a, b string) bool {
	x, y := sha256.Sum256([]byte(a)), sha256.Sum256([]byte(b))

	return subtle.ConstantTimeCompare(x[:], y[:]) == 1
}

// takeCookie removes the login's cookie from a request (so that Buggregator never records it), reporting whether it's
// valid. The others stay.
func (f *front) takeCookie(r *http.Request) bool {
	valid := false
	kept := []string{}

	for _, line := range r.Header.Values("Cookie") {
		for _, part := range strings.Split(line, ";") {
			part = strings.TrimSpace(part)

			if value, found := strings.CutPrefix(part, cookieName+"="); found {
				valid = valid || same(value, f.token)
			} else if part != "" {
				kept = append(kept, part)
			}
		}
	}

	r.Header.Del("Cookie")

	if len(kept) > 0 {
		r.Header.Set("Cookie", strings.Join(kept, "; "))
	}

	return valid
}

// ServeHTTP passes a request on to Buggregator, if it's a program's or logged in.
func (f *front) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	needed := private(r)
	cookie := f.takeCookie(r)
	name, password, given := r.BasicAuth()
	login := given && name == userName && same(password, f.password)

	// The login is this program's, not an event's: Buggregator would take its user name for an event's type, and keep it
	if login {
		r.Header.Del("Authorization")
	}

	if needed && !login && !cookie {
		if given {
			time.Sleep(time.Second)
		}

		w.Header().Set("WWW-Authenticate", `Basic realm="Buggregator", charset="UTF-8"`)
		w.Header().Set("Cache-Control", "no-store")
		http.Error(w, "The user name and password are on Buggregator's page in the NAS's dashboard", http.StatusUnauthorized)

		return
	}

	if needed {
		r.Header.Del("Authorization")
	}

	// Not every browser sends the password with a WebSocket: a cookie does it for them
	if needed && login && !cookie {
		http.SetCookie(w, &http.Cookie{
			Name: cookieName, Value: f.token, Path: "/", HttpOnly: true, SameSite: http.SameSiteLaxMode,
			Secure: r.Header.Get("X-Forwarded-Proto") == "https",
		})
	}

	f.proxy.ServeHTTP(w, r)
}

// dropRoot switches to the given user and group, dropping all other groups.
func dropRoot(uid, gid string) error {
	u, err := strconv.Atoi(uid)

	if err != nil || u <= 0 {
		return errors.New("not a user's ID: " + uid)
	}

	g, err := strconv.Atoi(gid)

	if err != nil || g <= 0 {
		return errors.New("not a group's ID: " + gid)
	}

	if err := syscall.Setgroups([]int{}); err != nil {
		return err
	}

	if err := syscall.Setgid(g); err != nil {
		return err
	}

	return syscall.Setuid(u)
}

func main() {
	log.SetFlags(log.LstdFlags)
	log.SetPrefix("front: ")

	if len(os.Args) < 6 {
		fmt.Fprintln(os.Stderr, "Usage: buggregator_front <uid> <gid> <listen address> <Buggregator's address> <buggregator> [arguments...]")
		os.Exit(2)
	}

	password := os.Getenv(passwordEnv)
	os.Unsetenv(passwordEnv)

	if password == "" {
		log.Fatal("no password in " + passwordEnv)
	}

	if err := dropRoot(os.Args[1], os.Args[2]); err != nil {
		log.Fatal("could not switch user: ", err)
	}

	_, port, err := net.SplitHostPort(os.Args[3])

	if err != nil {
		log.Fatal(err)
	}

	listener, err := net.Listen("tcp", os.Args[3])

	if err != nil {
		log.Fatal(err)
	}

	child := exec.Command(os.Args[5], os.Args[6:]...)
	child.Stdout, child.Stderr = os.Stdout, os.Stderr
	// Killed with this program, however it ends
	child.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}

	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGTERM, syscall.SIGINT)

	started := make(chan error)
	ended := make(chan error, 1)

	go func() {
		// Pdeathsig follows the thread that started it, so this one stays with it
		runtime.LockOSThread()
		started <- child.Start()
		ended <- child.Wait()
	}()

	if err := <-started; err != nil {
		log.Fatal(err)
	}

	target := &url.URL{Scheme: "http", Host: os.Args[4]}
	server := &http.Server{Handler: newFront(target, password, port), ReadHeaderTimeout: 20 * time.Second}

	go func() {
		log.Print("listening on ", os.Args[3])
		log.Print(server.Serve(listener))
		signals <- syscall.SIGTERM
	}()

	select {
	case <-signals:
		child.Process.Signal(syscall.SIGTERM)

		select {
		case <-ended:
		case <-time.After(8 * time.Second):
			child.Process.Kill()
		}
	case err := <-ended:
		log.Fatal("Buggregator stopped: ", err)
	}
}
