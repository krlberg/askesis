package main

import (
	"context"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

const secret = "https://video.example/stream"

func player(id, title, channel, category string) string {
	return fmt.Sprintf(`{"videoDetails":{"videoId":%q,"title":%q,"author":%q,"channelId":"UC123"},"microformat":{"playerMicroformatRenderer":{"category":%q,"ownerProfileUrl":"http://www.youtube.com/@%s"}},"playabilityStatus":{"status":"OK"},"streamingData":{"url":%q}}`,
		id, title, channel, category, channel, secret)
}

func readCert(t *testing.T, path string) *x509.Certificate {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	block, _ := pem.Decode(b)
	c, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

func TestRules(t *testing.T) {
	learn, quietOnly := rules{Learning: true, Channels: []string{"@Friend"}}, rules{NoMusic: true}
	for _, c := range []struct {
		what     string
		r        rules
		category string
		title    string
		handle   string
		want     bool
	}{
		{"a lecture", learn, "Education", "Linear algebra", "someone", true},
		{"science", learn, "Science & Technology", "How chips work", "someone", true},
		{"gaming", learn, "Gaming", "Let's play", "someone", false},
		{"no label at all", learn, "", "Something", "someone", false},
		{"an allowed channel", learn, "Gaming", "Let's play", "friend", true},
		{"music", quietOnly, "Music", "A song", "someone", false},
		{"music under another label", quietOnly, "Entertainment", "Artist - Song (Official Video)", "someone", false},
		{"a playlist under another label", quietOnly, "People & Blogs", "Summer Playlist 2026", "someone", false},
		{"study music labelled as learning", quietOnly, "Education", "3 Hours of Study Music", "someone", false},
		{"lofi", quietOnly, "Entertainment", "lofi beats to relax to", "someone", false},
		{"a lecture about music", quietOnly, "Education", "Why music gives you chills, with remix examples", "someone", true},
		{"a programming playlist", quietOnly, "Education", "Python course, full playlist", "someone", true},
		{"anything else without music", quietOnly, "Gaming", "Let's play", "someone", true},
	} {
		if got, why := c.r.allows(video{id: "x", title: c.title, handle: c.handle, category: c.category}); got != c.want {
			t.Errorf("%s: allowed %v (%s), want %v", c.what, got, why, c.want)
		}
	}
}

func TestOnlyYouTube(t *testing.T) {
	h := newHandler(rules{Learning: true}, func(context.Context, string, string) (net.Conn, error) { return nil, errors.New("offline") }, nil)
	get := func(host, path string) (int, string, http.Header) {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", "https://"+host+path, nil))
		return w.Code, w.Body.String(), w.Header()
	}
	if code, _, _ := get("example.org", "/"); code != http.StatusMisdirectedRequest {
		t.Errorf("another site got through: %d", code)
	}
	if code, _, h := get("www.youtube.com", "/shorts/abc"); code != http.StatusFound || h.Get("Location") != "/watch?v=abc" {
		t.Errorf("a Short didn't become a normal video: %d %q", code, h.Get("Location"))
	}
	if code, body, _ := get("www.youtube.com", "/watch?v=abc"); code != http.StatusBadGateway || !strings.Contains(body, "be reached right now") {
		t.Errorf("offline should say so: %d", code)
	}
}

func TestAnswers(t *testing.T) {
	f := &filter{rules: rules{Learning: true, Until: "until 18:00"}, known: map[string]video{}}
	for _, c := range []struct {
		category string
		plays    bool
	}{{"Education", true}, {"Music", false}, {"Gaming", false}} {
		raw := player("abc", "Title", "someone", c.category)
		out, err := f.json([]byte(raw))
		if err != nil || strings.Contains(string(out), secret) != c.plays {
			t.Errorf("%s as data: plays %v, want %v (%v)", c.category, !c.plays, c.plays, err)
		}
		out, err = f.page([]byte("<html><head></head><script>var ytInitialPlayerResponse = " + raw + ";</script></html>"))
		if err != nil || strings.Contains(string(out), secret) != c.plays {
			t.Errorf("%s in a page: plays %v, want %v (%v)", c.category, !c.plays, c.plays, err)
		}
	}
	if out, err := f.json([]byte(`{"streamingData": {"url": "` + secret)); err == nil && strings.Contains(string(out), secret) {
		t.Error("an answer that can't be read must stay closed")
	}
}

func TestCertificateOnlyForYouTube(t *testing.T) {
	dir := t.TempDir()
	if err := makeCert(dir); err != nil {
		t.Fatal(err)
	}
	root, leaf := readCert(t, dir+"/root.pem"), readCert(t, dir+"/youtube.pem")
	pool := x509.NewCertPool()
	pool.AddCert(root)
	for host, want := range map[string]bool{"www.youtube.com": true, "youtube.com": true, "google.com": false, "bank.example": false} {
		if _, err := leaf.Verify(x509.VerifyOptions{Roots: pool, DNSName: host}); (err == nil) != want {
			t.Errorf("%s: %v", host, err)
		}
	}
	if len(root.PermittedDNSDomains) == 0 || !root.PermittedDNSDomainsCritical {
		t.Error("the root isn't limited to YouTube")
	}
}
