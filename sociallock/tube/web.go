// The web filter: a proxy on this Mac that every browser has to go through while a lock asks for it.
//
// A browser tells a proxy the name of the site before anything is encrypted, and before a VPN carries it away. So the
// name can be checked here whatever VPN is on. If you use a proxy of your own, everything goes on to it from here. If
// that one wants a login, your browser asks you for it, and it's passed on; it's never written down.
// The check itself: Cloudflare's family service (or AdGuard's, if that can't be reached), which refuses adult sites and points search engines at their safe
// version. Nothing is stored or logged, and nothing encrypted is opened.
//
//	askesis-tube web           reads lines of JSON (settings) on stdin, stops when stdin closes
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

type webSettings struct {
	Upstream string `json:"upstream"` // your own proxy: http://host:port or socks5://host:port
	Hosts    string `json:"hosts"`    // the hosts file, with the websites other locks block
	Lookup   string `json:"lookup"`   // tests: another lookup service
}

// The services that know which sites are for adults, and their addresses, so finding them needs no lookup. AdGuard's is
// only asked when a network doesn't let Cloudflare's through.
var families = []string{"https://family.cloudflare-dns.com/dns-query", "https://family.adguard-dns.com/resolve"}
var familyAt = map[string][]string{
	"family.cloudflare-dns.com:443": {"1.1.1.3:443", "1.0.0.3:443", "[2606:4700:4700::1113]:443"},
	"family.adguard-dns.com:443":    {"94.140.14.15:443", "94.140.15.16:443"},
}

// AdGuard's answer for a blocked site is the address of a page that says so.
var blockedAt = map[string]bool{"94.140.14.33": true, "94.140.14.34": true, "94.140.14.35": true}

// Where the family service sends a search engine for its safe version.
var safeSearch = map[string]bool{"forcesafesearch.google.com": true, "strict.bing.com": true, "safe.duckduckgo.com": true,
	"restrict.youtube.com": true, "restrictmoderate.youtube.com": true, "safesearch.pixabay.com": true}

// Websites whose whole point is to show another website.
var relays = strings.Fields(`croxyproxy.com croxyproxy.net croxyproxy.rocks croxy.network croxy.org blockaway.net proxysite.com hidester.com
	kproxy.com hide.me hidemyass.com whoer.net 4everproxy.com proxyium.com plainproxies.com proxyscrape.com steganos.com filterbypass.me
	unblockit.how genmirror.com zalmos.com vpnbook.com megaproxy.com anonymouse.org proxfree.com tor2web.org onion.ly onion.ws translate.goog`)

var errBlocked, errUnchecked = errors.New("blocked"), errors.New("couldn't be checked")

// needsLogin means your own proxy wants to know who you are. ask is how it put the question.
type needsLogin struct{ ask []string }

func (needsLogin) Error() string { return "your proxy wants a login" }

// The answer your browser gave to that question, for as long as one request takes.
type loginKey struct{}

func withLogin(req *http.Request) context.Context {
	return context.WithValue(req.Context(), loginKey{}, req.Header.Get("Proxy-Authorization"))
}

func login(ctx context.Context) string { s, _ := ctx.Value(loginKey{}).(string); return s }

type verdict struct {
	err   error
	addrs []string // where to go instead of asking again: only for a safe search
	until time.Time
}

type web struct {
	mu       sync.Mutex
	set      webSettings
	upstream *url.URL
	known    map[string]verdict
	names    map[string]string // from the hosts file
	stamp    time.Time
	looked   time.Time
	lookup   *http.Client
	dialer   net.Dialer
	away     bool          // the first lookup service can't be reached
	looking  chan struct{} // closed when the look at that, which is going on now, is over
	lookedAt time.Time
}

func newWeb() *web {
	w := &web{known: map[string]verdict{}, names: map[string]string{}, dialer: net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}}
	w.lookup = &http.Client{Timeout: 7 * time.Second, Transport: &http.Transport{ForceAttemptHTTP2: true, IdleConnTimeout: 90 * time.Second,
		TLSHandshakeTimeout: 5 * time.Second, DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if familyAt[addr] == nil {
				return w.dialer.DialContext(ctx, network, addr) // tests
			}
			var err error
			for _, a := range familyAt[addr] {
				try, stop := context.WithTimeout(ctx, 2*time.Second)
				var c net.Conn
				c, err = w.out(try, a)
				stop()
				if err == nil {
					return c, nil
				}
				if errors.As(err, &needsLogin{}) { // a lookup is harmless: it may go around your proxy if the network lets it
					d := net.Dialer{Timeout: 1500 * time.Millisecond}
					if c, e := d.DialContext(ctx, network, a); e == nil {
						return c, nil
					}
					return nil, err
				}
			}
			return nil, err
		}}}
	return w
}

func (w *web) use(s webSettings) {
	w.mu.Lock()
	defer w.mu.Unlock()
	u, err := url.Parse(s.Upstream)
	if err != nil || s.Upstream == "" || u.Port() == "" || u.Scheme != "http" && u.Scheme != "socks5" {
		u = nil
	}
	if s != w.set {
		w.known, w.stamp = map[string]verdict{}, time.Time{}
	}
	w.set, w.upstream = s, u
}

// ------------------------------------------------------------------------------------- may this site open?

func cleanHost(h string) string {
	return strings.TrimSuffix(strings.ToLower(strings.Trim(h, "[]")), ".")
}

// listed looks a name up in the hosts file: a browser that uses a proxy never reads that file itself.
func (w *web) listed(host string) (string, bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.set.Hosts != "" && time.Since(w.looked) > time.Second {
		w.looked = time.Now()
		if st, err := os.Stat(w.set.Hosts); err == nil && !st.ModTime().Equal(w.stamp) {
			if b, err := os.ReadFile(w.set.Hosts); err == nil {
				w.stamp, w.names = st.ModTime(), map[string]string{}
				for _, ln := range strings.Split(string(b), "\n") {
					ln, _, _ = strings.Cut(ln, "#")
					f := strings.Fields(ln)
					for i := 1; i < len(f); i++ {
						if _, ok := w.names[cleanHost(f[i])]; !ok {
							w.names[cleanHost(f[i])] = f[0]
						}
					}
				}
			}
		}
	}
	a, ok := w.names[host]
	return a, ok
}

func (w *web) check(ctx context.Context, host string) verdict {
	if a, ok := w.listed(host); ok {
		if ip, err := netip.ParseAddr(a); err == nil && ip.IsUnspecified() {
			return verdict{err: errBlocked}
		}
		return verdict{addrs: []string{a}}
	}
	if _, err := netip.ParseAddr(host); err == nil || !strings.Contains(host, ".") || strings.HasSuffix(host, ".local") || host == "captive.apple.com" {
		return verdict{}
	}
	for _, r := range relays {
		if host == r || strings.HasSuffix(host, "."+r) {
			return verdict{err: errBlocked}
		}
	}
	w.mu.Lock()
	v, ok := w.known[host]
	service := w.set.Lookup
	w.mu.Unlock()
	if ok && time.Now().Before(v.until) {
		return v
	}
	ask := families
	if service != "" {
		ask = []string{service}
	}
	v = w.askAny(ctx, ask, host)
	if errors.As(v.err, &needsLogin{}) {
		return v // not something to remember
	}
	w.mu.Lock()
	if len(w.known) > 20000 {
		w.known = map[string]verdict{}
	}
	w.known[host] = v
	w.mu.Unlock()
	return v
}

// How long the first service may take to say anything at all, and how often it's tried again while it can't be reached.
var lookFor, lookAgain = 5 * time.Second, 30 * time.Second

// askAny asks the first service, and the second one only if that fails. On a network that doesn't let the first one through,
// every new site would wait 12 seconds for that, so then the second one is asked at once, until the first one is back.
func (w *web) askAny(ctx context.Context, services []string, host string) verdict {
	if len(services) == 1 {
		return w.ask(ctx, services[0], host)
	}
	w.mu.Lock()
	away, age := w.away, time.Since(w.lookedAt)
	w.mu.Unlock()
	if away && age > lookAgain {
		looked := w.look(ctx, services)
		if age > 10*lookAgain { // too long ago to go by
			select {
			case <-looked:
			case <-ctx.Done():
				return verdict{err: errUnchecked}
			}
			w.mu.Lock()
			away = w.away
			w.mu.Unlock()
		}
	}
	if away {
		if v := w.ask(ctx, services[1], host); v.err != errUnchecked {
			return v
		}
		return w.ask(ctx, services[0], host)
	}
	first := make(chan verdict, 1)
	go func() { first <- w.ask(ctx, services[0], host) }()
	slow, looked := time.After(time.Second), (<-chan struct{})(nil)
	for !away {
		select {
		case v := <-first:
			if v.err != errUnchecked {
				return v
			}
			away = true
		case <-slow:
			looked = w.look(ctx, services)
		case <-looked:
			looked = nil
			w.mu.Lock()
			away = w.away
			w.mu.Unlock()
		}
	}
	v := w.ask(ctx, services[1], host)
	select {
	case late := <-first:
		if late.err != errUnchecked {
			return late
		}
	default:
	}
	return v
}

// look finds out whether the first service can't be reached while the second one can (if neither can, the network is down, and
// that says nothing). It has connections of its own and asks for a name everybody knows: one website that is slow or that the
// service doesn't like says nothing either. Any answer will do. What it returns closes when it's done.
func (w *web) look(ctx context.Context, services []string) <-chan struct{} {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.looking != nil {
		return w.looking
	}
	done := make(chan struct{})
	w.looking = done
	fresh := w.lookup.Transport.(*http.Transport).Clone()
	fresh.DisableKeepAlives = true
	there := func(service string) error {
		ctx, stop := context.WithTimeout(context.WithoutCancel(ctx), lookFor)
		defer stop()
		req, err := http.NewRequestWithContext(ctx, "GET", service+"?type=A&name=example.com", nil)
		if err != nil {
			return err
		}
		res, err := fresh.RoundTrip(req)
		if err == nil {
			res.Body.Close()
		}
		return err
	}
	go func() {
		err := there(services[0])
		// (the first one a second time: the network may have come back in between)
		away := err != nil && !errors.As(err, &needsLogin{}) && there(services[1]) == nil && there(services[0]) != nil
		w.mu.Lock()
		w.away, w.looking, w.lookedAt = away, nil, time.Now()
		w.mu.Unlock()
		close(done)
	}()
	return done
}

func (w *web) ask(ctx context.Context, service, host string) verdict {
	bad := verdict{err: errUnchecked, until: time.Now().Add(2 * time.Second)}
	for range 2 { // a connection that went stale, for example after a change of network
		req, err := http.NewRequestWithContext(ctx, "GET", service+"?type=A&name="+url.QueryEscape(host), nil)
		if err != nil {
			return bad
		}
		req.Header.Set("Accept", "application/dns-json")
		res, err := w.lookup.Do(req)
		if n := (needsLogin{}); errors.As(err, &n) {
			return verdict{err: n}
		}
		if err != nil {
			w.lookup.CloseIdleConnections()
			continue
		}
		var a struct {
			Status  *int
			Comment json.RawMessage // a text or a list of them
			Answer  []struct {
				Type int
				TTL  int
				Data string `json:"data"`
			}
		}
		err = json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&a)
		res.Body.Close()
		if err != nil || res.StatusCode != 200 || a.Status == nil {
			return bad
		}
		v, safe := verdict{until: time.Now().Add(5 * time.Minute)}, false
		for _, r := range a.Answer {
			if r.Type == 5 && safeSearch[cleanHost(r.Data)] {
				safe = true
			}
			if ip, err := netip.ParseAddr(r.Data); err == nil {
				if ip.IsUnspecified() || blockedAt[r.Data] {
					return verdict{err: errBlocked, until: v.until}
				}
				v.addrs = append(v.addrs, r.Data)
			}
		}
		if bytes.Contains(a.Comment, []byte("EDE(17)")) {
			return verdict{err: errBlocked, until: v.until}
		}
		if !safe {
			v.addrs = nil // this Mac's own lookup knows better, for example names inside a VPN
		}
		return v
	}
	return bad
}

// ------------------------------------------------------------------------------------- the way out

// out connects to host:port, through your own proxy if you have one.
func (w *web) out(ctx context.Context, addr string) (net.Conn, error) {
	w.mu.Lock()
	up := w.upstream
	w.mu.Unlock()
	if up == nil {
		return w.dialer.DialContext(ctx, "tcp", addr)
	}
	c, err := w.dialer.DialContext(ctx, "tcp", up.Host)
	if err != nil {
		return nil, err
	}
	c.SetDeadline(time.Now().Add(15 * time.Second))
	if up.Scheme == "socks5" {
		err = socks5(c, addr, login(ctx))
	} else {
		err = httpConnect(c, addr, login(ctx))
	}
	if err != nil {
		c.Close()
		return nil, err
	}
	c.SetDeadline(time.Time{})
	return c, nil
}

func httpConnect(c net.Conn, addr, login string) error {
	if login != "" {
		login = "Proxy-Authorization: " + login + "\r\n"
	}
	if _, err := fmt.Fprintf(c, "CONNECT %s HTTP/1.1\r\nHost: %s\r\n%s\r\n", addr, addr, login); err != nil {
		return err
	}
	var head []byte
	for b := make([]byte, 1); !bytes.HasSuffix(head, []byte("\r\n\r\n")); { // byte by byte: what follows belongs to the site
		if _, err := io.ReadFull(c, b); err != nil {
			return err
		}
		if head = append(head, b[0]); len(head) > 16<<10 {
			return errors.New("your proxy's answer is too long")
		}
	}
	f := strings.Fields(string(head))
	if len(f) < 2 || !strings.HasPrefix(f[0], "HTTP/") || f[1] != "200" && f[1] != "407" {
		return errors.New("your proxy refused")
	}
	if f[1] == "407" {
		var n needsLogin
		for _, ln := range strings.Split(string(head), "\r\n") {
			if k, v, _ := strings.Cut(ln, ":"); strings.EqualFold(k, "Proxy-Authenticate") {
				n.ask = append(n.ask, strings.TrimSpace(v))
			}
		}
		if len(n.ask) == 0 {
			return errors.New("your proxy refused")
		}
		return n
	}
	return nil
}

// basic reads the name and password out of a browser's answer: a SOCKS proxy wants them apart.
func basic(login string) (name, password string, ok bool) {
	r := http.Request{Header: http.Header{"Authorization": {login}}}
	name, password, ok = r.BasicAuth()
	return name, password, ok && name != "" && len(name) < 256 && len(password) < 256
}

func socks5(c net.Conn, addr, login string) error {
	host, p, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	port, err := strconv.ParseUint(p, 10, 16)
	if err != nil || len(host) > 255 {
		return errors.New("not an address")
	}
	b := []byte{5, 1, 0}
	name, password, known := basic(login)
	if known {
		b = []byte{5, 2, 0, 2}
	}
	if _, err = c.Write(b); err != nil {
		return err
	}
	r := make([]byte, 4)
	if _, err = io.ReadFull(c, r[:2]); err != nil || r[0] != 5 {
		return errors.New("your proxy refused")
	}
	who := needsLogin{[]string{`Basic realm="Your proxy", charset="UTF-8"`}} // a browser can't be asked by a SOCKS proxy itself
	if r[1] == 2 && known {
		b = append([]byte{1, byte(len(name))}, name...)
		b = append(append(b, byte(len(password))), password...)
		if _, err = c.Write(b); err != nil {
			return err
		}
		if _, err = io.ReadFull(c, r[:2]); err != nil || r[1] != 0 {
			return who
		}
	} else if r[1] != 0 {
		return who
	}
	b = []byte{5, 1, 0}
	if ip, e := netip.ParseAddr(host); e != nil {
		b = append(append(b, 3, byte(len(host))), host...)
	} else if ip.Is4() {
		b = append(append(b, 1), ip.AsSlice()...)
	} else {
		b = append(append(b, 4), ip.AsSlice()...)
	}
	if _, err = c.Write(binary.BigEndian.AppendUint16(b, uint16(port))); err != nil {
		return err
	}
	if _, err = io.ReadFull(c, r); err != nil || r[1] != 0 {
		return errors.New("your proxy couldn't connect")
	}
	n := map[byte]int{1: 4, 4: 16}[r[3]]
	if r[3] == 3 {
		if _, err = io.ReadFull(c, r[:1]); err != nil {
			return err
		}
		n = int(r[0])
	}
	_, err = io.CopyN(io.Discard, c, int64(n+2))
	return err
}

// dial checks a site and connects to it.
func (w *web) dial(ctx context.Context, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	v := w.check(ctx, cleanHost(host))
	if v.err != nil {
		return nil, v.err
	}
	for _, a := range v.addrs {
		if ip, e := netip.ParseAddr(a); e == nil && ip.IsLoopback() { // a site another lock handles on this Mac
			return w.dialer.DialContext(ctx, "tcp", net.JoinHostPort(a, port))
		}
		var c net.Conn
		if c, err = w.out(ctx, net.JoinHostPort(a, port)); err == nil {
			return c, nil
		}
	}
	if len(v.addrs) > 0 {
		return nil, err
	}
	return w.out(ctx, net.JoinHostPort(cleanHost(host), port))
}

func (w *web) ServeHTTP(rw http.ResponseWriter, req *http.Request) {
	switch {
	case req.Method == http.MethodConnect:
		w.tunnel(rw, req)
	case req.URL.Host == "" && req.URL.Path == "/askesis.pac":
		rw.Header().Set("Content-Type", "application/x-ns-proxy-autoconfig")
		rw.Header().Set("Cache-Control", "no-store")
		fmt.Fprintf(rw, pac, req.Host)
	case req.URL.Scheme == "http" && req.URL.Host != "":
		w.plain(rw, req)
	default:
		http.Error(rw, "Askesis web filter", http.StatusBadRequest)
	}
}

// If this filter is gone, apps go straight out instead of losing the internet. The service watches that browsers don't.
const pac = `function FindProxyForURL(url, host) {
  if (isPlainHostName(host) || dnsDomainIs(host, ".local") || host == "[::1]" ||
      /^(127|10|169\.254|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9.]+$/.test(host)) return "DIRECT";
  return "PROXY %s; DIRECT";
}
`

func refuse(rw http.ResponseWriter, err error) {
	code, why := http.StatusBadGateway, "This website can't be reached right now."
	if n := (needsLogin{}); errors.As(err, &n) {
		rw.Header()["Proxy-Authenticate"] = n.ask
		code, why = http.StatusProxyAuthRequired, "Your proxy wants a username and password."
	}
	if errors.Is(err, errBlocked) {
		code, why = http.StatusForbidden, "This website is blocked right now."
	} else if errors.Is(err, errUnchecked) {
		why = "This website couldn't be checked, so it stays closed. Is the internet working?"
	}
	rw.Header().Set("Content-Type", "text/html; charset=utf-8")
	rw.Header().Set("Cache-Control", "no-store")
	rw.WriteHeader(code)
	fmt.Fprintf(rw, `<!doctype html><title>Askesis</title><body style="font:18px -apple-system;text-align:center;margin-top:20vh;color:#333"><h1>Askesis</h1><p>%s</p>`, why)
}

func (w *web) plain(rw http.ResponseWriter, req *http.Request) {
	who := withLogin(req)
	t := &http.Transport{DialContext: func(_ context.Context, _, addr string) (net.Conn, error) { return w.dial(who, addr) },
		DisableKeepAlives: true, DisableCompression: true, ResponseHeaderTimeout: 2 * time.Minute}
	out := req.Clone(req.Context())
	out.RequestURI, out.Host = "", req.URL.Host // the site that was checked, whatever the request claims
	up := req.Header.Get("Upgrade")
	for _, k := range append(strings.Split(req.Header.Get("Connection"), ","), "Connection", "Proxy-Connection", "Proxy-Authorization", "Keep-Alive", "Te", "Trailer", "Upgrade") {
		out.Header.Del(strings.TrimSpace(k))
	}
	if up != "" { // plain websockets: browsers use CONNECT for them
		http.Error(rw, "Not supported", http.StatusNotImplemented)
		return
	}
	res, err := t.RoundTrip(out)
	if err != nil {
		refuse(rw, err)
		return
	}
	defer res.Body.Close()
	for k, vs := range res.Header {
		if k != "Connection" && k != "Keep-Alive" && k != "Transfer-Encoding" {
			rw.Header()[k] = vs
		}
	}
	rw.WriteHeader(res.StatusCode)
	flushing := http.NewResponseController(rw)
	buf := make([]byte, 32<<10)
	for {
		n, err := res.Body.Read(buf)
		if n > 0 {
			if _, e := rw.Write(buf[:n]); e != nil {
				return
			}
			flushing.Flush()
		}
		if err != nil {
			return
		}
	}
}

func (w *web) tunnel(rw http.ResponseWriter, req *http.Request) {
	ctx, stop := context.WithTimeout(withLogin(req), 25*time.Second)
	site, err := w.dial(ctx, req.Host)
	stop()
	if err != nil {
		refuse(rw, err)
		return
	}
	defer site.Close()
	c, rest, err := http.NewResponseController(rw).Hijack()
	if err != nil {
		return
	}
	defer c.Close()
	c.SetDeadline(time.Time{})
	if _, err = io.WriteString(c, "HTTP/1.1 200 Connection established\r\n\r\n"); err != nil {
		return
	}
	go func() {
		io.Copy(c, site)
		c.Close()
		site.Close()
	}()
	// The site's name is in the first message too. If it's another one than the browser asked for, that one has to be fine too.
	first, name := peekName(rest)
	if name = cleanHost(name); name != "" && name != cleanHost(hostOnly(req.Host)) {
		ctx, stop := context.WithTimeout(context.WithoutCancel(withLogin(req)), 15*time.Second)
		v := w.check(ctx, name)
		stop()
		if v.err != nil {
			return
		}
	}
	if _, err = site.Write(first); err != nil {
		return
	}
	io.Copy(site, rest)
	if t, ok := site.(*net.TCPConn); ok {
		t.CloseWrite()
		time.Sleep(2 * time.Second)
	}
}

// peekName reads the start of a connection, and the site's name if it's an encrypted one.
func peekName(r *bufio.ReadWriter) ([]byte, string) {
	b := make([]byte, 5, 2048)
	n, err := r.Read(b)
	if err != nil {
		return b[:n], ""
	}
	if b = b[:n]; b[0] != 22 {
		return b, ""
	}
	for len(b) < 5 {
		one, err := r.ReadByte()
		if err != nil {
			return b, ""
		}
		b = append(b, one)
	}
	size := int(binary.BigEndian.Uint16(b[3:5]))
	if size > 17<<10 {
		return b, ""
	}
	body := make([]byte, size)
	n, _ = io.ReadFull(r, body)
	b = append(b, body[:n]...)
	name := ""
	tls.Server(readOnly{bytes.NewReader(b)}, &tls.Config{GetConfigForClient: func(h *tls.ClientHelloInfo) (*tls.Config, error) {
		name = h.ServerName
		return nil, errBlocked
	}}).Handshake()
	return b, name
}

type readOnly struct{ io.Reader }

func (readOnly) Write(b []byte) (int, error)      { return len(b), nil }
func (readOnly) Close() error                     { return nil }
func (readOnly) LocalAddr() net.Addr              { return &net.TCPAddr{} }
func (readOnly) RemoteAddr() net.Addr             { return &net.TCPAddr{} }
func (readOnly) SetDeadline(time.Time) error      { return nil }
func (readOnly) SetReadDeadline(time.Time) error  { return nil }
func (readOnly) SetWriteDeadline(time.Time) error { return nil }

func serveWeb(args []string) error {
	fs := flag.NewFlagSet("web", flag.ExitOnError)
	fds := fs.String("fds", "", "already open listening sockets, like 3,4")
	listen := fs.String("listen", "", "an address to listen on instead (tests)")
	fs.Parse(args)
	ls, err := listeners(*fds, *listen)
	if err != nil {
		return err
	}
	w, in := newWeb(), json.NewDecoder(os.Stdin)
	var s webSettings
	if err := in.Decode(&s); err != nil {
		return err
	}
	w.use(s)
	srv := &http.Server{Handler: w, ReadHeaderTimeout: 20 * time.Second, IdleTimeout: 2 * time.Minute, ErrorLog: log.New(io.Discard, "", 0)}
	failed := make(chan error, len(ls)+1)
	for _, l := range ls {
		go func() { failed <- srv.Serve(l) }()
	}
	go func() { // new settings, until whoever started this is gone
		for {
			var s webSettings
			if in.Decode(&s) != nil {
				failed <- nil
				return
			}
			w.use(s)
		}
	}()
	fmt.Println("ready")
	return <-failed
}
