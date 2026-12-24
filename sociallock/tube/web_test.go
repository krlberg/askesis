package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"net"
	"net/http"
	"net/http/httptest"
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
