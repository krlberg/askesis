package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"encoding/binary"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"
)

func lookupServer(t *testing.T, answers map[string]string) *httptest.Server {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		a, ok := answers[r.URL.Query().Get("name")]
		if !ok {
			a = `{"Status":0,"Answer":[{"type":1,"data":"93.184.216.34"}]}`
		}
		w.Write([]byte(a))
	}))
	t.Cleanup(s.Close)
	return s
}

func TestVerdicts(t *testing.T) {
	s := lookupServer(t, map[string]string{
		"cloudflare.test": `{"Status":0,"Answer":[{"type":1,"data":"0.0.0.0"}],"Comment":["EDE(17): Filtered"]}`,
		"noted.test":      `{"Status":0,"Comment":"EDE(17): Filtered"}`,
		"adguard.test":    `{"Status":0,"Answer":[{"type":1,"data":"94.140.14.35"}]}`,
		"search.test":     `{"Status":0,"Answer":[{"type":5,"data":"forcesafesearch.google.com."},{"type":1,"data":"216.239.38.120"}]}`,
		"broken.test":     `<html>log in to the hotel</html>`,
	})
	hosts := filepath.Join(t.TempDir(), "hosts")
	os.WriteFile(hosts, []byte("0.0.0.0 slack.com # work\n:: slack.com\n127.77.0.1 www.youtube.com\n"), 0o644)
	w := newWeb()
	w.use(webSettings{Lookup: s.URL, Hosts: hosts})
	for host, want := range map[string]error{"cloudflare.test": errBlocked, "noted.test": errBlocked, "adguard.test": errBlocked, "slack.com": errBlocked,
		"www.croxyproxy.com": errBlocked, "broken.test": errUnchecked, "search.test": nil, "fine.test": nil, "www.youtube.com": nil, "10.0.0.1": nil, "printer": nil} {
		if v := w.check(context.Background(), host); v.err != want {
			t.Errorf("%s: %v, not %v", host, v.err, want)
		}
	}
	if v := w.check(context.Background(), "search.test"); len(v.addrs) != 1 || v.addrs[0] != "216.239.38.120" {
		t.Errorf("safe search goes to %v", v.addrs)
	}
	if v := w.check(context.Background(), "fine.test"); v.addrs != nil {
		t.Error("an ordinary site is looked up by this Mac itself")
	}
	if v := w.check(context.Background(), "www.youtube.com"); len(v.addrs) != 1 || v.addrs[0] != "127.77.0.1" {
		t.Error("YouTube has to go to its own filter")
	}
}

func TestPeekName(t *testing.T) {
	a, b := net.Pipe()
	go tls.Client(a, &tls.Config{ServerName: "hidden.test"}).Handshake()
	first, name := peekName(bufio.NewReadWriter(bufio.NewReader(b), nil))
	if name != "hidden.test" || len(first) < 100 || first[0] != 22 {
		t.Errorf("%q in %d bytes", name, len(first))
	}
	for _, junk := range [][]byte{{}, {22}, {22, 3, 1, 255, 255, 0}, {22, 3, 1, 0, 3, 1, 2}, []byte("GET / HTTP/1.1\r\n\r\n")} {
		if got, name := peekName(bufio.NewReadWriter(bufio.NewReader(bytes.NewReader(junk)), nil)); name != "" || !bytes.HasPrefix(junk, got) {
			t.Errorf("%v became %v %q", junk, got, name)
		}
	}
}

// Your own proxy with a login, in both kinds. Every name leads to the same pretend website.
func proxyWithLogin(t *testing.T, kind, site string) string {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	join := func(c net.Conn, r io.Reader) {
		o, err := net.Dial("tcp", site)
		if err != nil {
			return
		}
		defer o.Close()
		go io.Copy(o, r)
		io.Copy(c, o)
	}
	one := func(c net.Conn) {
		defer c.Close()
		r := bufio.NewReader(c)
		if kind == "http" {
			req, err := http.ReadRequest(r)
			if err != nil {
				return
			}
			if n, p, ok := basic(req.Header.Get("Proxy-Authorization")); !ok || n != "me" || p != "pa:ss" {
				io.WriteString(c, "HTTP/1.1 407 Who are you\r\nProxy-Authenticate: Basic realm=\"Work\"\r\nContent-Length: 0\r\n\r\n")
				return
			}
			io.WriteString(c, "HTTP/1.1 200 OK\r\n\r\n")
			join(c, r)
			return
		}
		read := func(n int) []byte { b := make([]byte, n); io.ReadFull(r, b); return b }
		if !bytes.Contains(read(int(read(2)[1])), []byte{2}) {
			c.Write([]byte{5, 255})
			return
		}
		c.Write([]byte{5, 2})
		n := string(read(int(read(2)[1])))
		if p := string(read(int(read(1)[0]))); n != "me" || p != "pa:ss" {
			c.Write([]byte{1, 1})
			return
		}
		c.Write([]byte{1, 0})
		switch h := read(4); h[3] {
		case 1:
			read(4)
		case 3:
			read(int(read(1)[0]))
		}
		binary.BigEndian.Uint16(read(2))
		c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
		join(c, r)
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go one(c)
		}
	}()
	return kind + "://" + l.Addr().String()
}

func TestProxyLogin(t *testing.T) {
	names := lookupServer(t, map[string]string{"adult.test": `{"Status":0,"Answer":[{"type":1,"data":"0.0.0.0"}]}`})
	hello := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Proxy-Authorization") != "" {
			t.Error("the website saw the login of your proxy")
		}
		io.WriteString(w, "hello")
	})
	plain, secure := httptest.NewServer(hello), httptest.NewTLSServer(hello)
	defer plain.Close()
	defer secure.Close()
	for _, kind := range []string{"http", "socks5"} {
		for scheme, site := range map[string]*httptest.Server{"http": plain, "https": secure} {
			w := newWeb()
			w.use(webSettings{Lookup: names.URL, Upstream: proxyWithLogin(t, kind, site.Listener.Addr().String())})
			front := httptest.NewServer(w)
			get := func(user *url.Userinfo, host string) (int, string) {
				u, _ := url.Parse(front.URL)
				u.User = user
				c := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(u), DisableKeepAlives: true, TLSClientConfig: &tls.Config{InsecureSkipVerify: true}}}
				res, err := c.Get(scheme + "://" + host + "/")
				if err != nil {
					return 0, err.Error()
				}
				defer res.Body.Close()
				b, _ := io.ReadAll(res.Body)
				return res.StatusCode, string(b)
			}
			if code, body := get(url.UserPassword("me", "pa:ss"), "fine.test"); code != 200 || body != "hello" {
				t.Errorf("%s over %s with the login: %d %s", scheme, kind, code, body)
			}
			for _, u := range []*url.Userinfo{nil, url.UserPassword("me", "wrong")} {
				if code, body := get(u, "fine.test"); code != 407 && body != scheme+"://fine.test/" && !bytes.Contains([]byte(body), []byte("Proxy Authentication Required")) {
					t.Errorf("%s over %s with %v: %d %s, not a question", scheme, kind, u, code, body)
				}
			}
			if code, body := get(url.UserPassword("me", "pa:ss"), "adult.test"); code == 200 || body == "hello" {
				t.Errorf("%s over %s: an adult site opened", scheme, kind)
			}
			front.Close()
		}
	}
}
