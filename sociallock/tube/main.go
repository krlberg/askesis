// askesis-tube filters YouTube on this Mac, underneath every browser.
//
// While a lock asks for it, /etc/hosts sends YouTube's addresses here. Each request goes on to YouTube
// unchanged. On the way back, YouTube's own label for the video (Education, Music...) is read, and a video
// that isn't allowed comes back without its stream. Nothing is stored or logged, and only YouTube's
// addresses are accepted.
//
//	askesis-tube cert DIR      makes a certificate that is only good for YouTube, and throws its signing key away
//	askesis-tube serve         reads one line of JSON (certificate, key, rules) on stdin, stops when stdin closes
//	askesis-tube web           the web filter (web.go)
package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"html"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Where YouTube's front servers really are: a name the hosts file never touches.
const upstream = "youtube-ui.l.google.com:443"

var hosts = map[string]bool{
	"www.youtube.com": true, "youtube.com": true, "m.youtube.com": true,
	"www.youtube-nocookie.com": true, "youtube-nocookie.com": true,
}

type rules struct {
	Learning bool     `json:"learning"` // only educational videos
	NoMusic  bool     `json:"no_music"`
	Channels []string `json:"channels"` // always allowed when only learning is
	Until    string   `json:"until"`    // shown on a blocked video
}

type config struct {
	Cert  string `json:"cert"`
	Key   string `json:"key"`
	Rules rules  `json:"rules"`
}

// ------------------------------------------------------------------------------------- the verdict

var learning = map[string]bool{"Education": true, "Science & Technology": true}

var musicWords = regexp.MustCompile(`(?i)official\s+(music\s+)?video|official\s+audio|official\s+visuali[sz]er|lyric\s+video|\blyrics?\b|` +
	`\bvisuali[sz]er\b|\bfeat\.|\bft\.|\bprod\.\s|\bsped\s*up\b|\bslowed\b|\bnightcore\b|\bremix\b|\bmusic\s+video\b|\bfull\s+album\b|\s-\sTopic\b|vevo\b|` +
	`\bsoundtrack\b|\bost\b|\binstrumental\b|\bkaraoke\b|\bmixtape\b|\bdj\s+(set|mix)\b|\bmegamix\b|\b(music|songs?|hits|party|summer|house|techno)\s+(mix|playlist)\b|\bbeats\s+to\b`)

// Music to have on in the background, whatever label it's under.
var backgroundMusic = regexp.MustCompile(`(?i)\blo-?\s?fi\b|\bbinaural\b|\b(study|studying|focus|concentration|deep\s+work|work|workout|gym|relaxing|calm|chill|sleep|sleeping|` +
	`background|ambient|meditation|piano|jazz|classical)\s+music\b|\bmusic\s+(for|to)\s+(study|work|focus|concentrat|cod|read|relax|sleep|gym|running)`)

type video struct{ id, title, author, channel, handle, category string }

func (r rules) allows(v video) (bool, string) {
	if r.NoMusic && (v.category == "Music" || backgroundMusic.MatchString(v.title) || !learning[v.category] && musicWords.MatchString(v.title+" "+v.author)) {
		return false, "No music right now"
	}
	if r.Learning && !learning[v.category] {
		for _, c := range r.Channels {
			if c = channelKey(c); c != "" && (c == channelKey(v.handle) || c == channelKey(v.channel) || c == channelKey(v.author)) {
				return true, ""
			}
		}
		if v.category == "" {
			return false, "This video couldn't be checked"
		}
		return false, "Not a learning video"
	}
	return true, ""
}

// channelKey makes "https://www.youtube.com/@Veritasium", "@veritasium" and "Veritasium" the same.
func channelKey(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if i := strings.Index(s, "youtube.com/"); i >= 0 {
		s = strings.TrimPrefix(strings.TrimPrefix(s[i+len("youtube.com/"):], "channel/"), "c/")
	}
	s, _, _ = strings.Cut(s, "?")
	s, _, _ = strings.Cut(s, "/")
	return strings.ReplaceAll(strings.TrimPrefix(s, "@"), " ", "")
}

// ------------------------------------------------------------------------------------- YouTube's answers

type object = map[string]any

func dig(v any, path ...string) any {
	for _, k := range path {
		m, ok := v.(object)
		if !ok {
			return nil
		}
		v = m[k]
	}
	return v
}

func text(v any, path ...string) string { s, _ := dig(v, path...).(string); return s }

func describe(p object) video {
	const mf = "playerMicroformatRenderer"
	return video{id: text(p, "videoDetails", "videoId"), title: text(p, "videoDetails", "title"), author: text(p, "videoDetails", "author"),
		channel: text(p, "videoDetails", "channelId"), handle: text(p, "microformat", mf, "ownerProfileUrl"), category: text(p, "microformat", mf, "category")}
}

type filter struct {
	rules  rules
	client *http.Client
	mu     sync.Mutex
	known  map[string]video
}

// judge empties a player answer if its video isn't allowed. It reports whether it changed anything.
func (f *filter) judge(p object) bool {
	if p["streamingData"] == nil {
		return false // nothing to play in it
	}
	v := describe(p)
	// The label is translated on a Dutch or German YouTube, and missing in some players: then ask in English.
	if ok, _ := f.rules.allows(v); !ok && v.id != "" && !(v.category == "Music" && f.rules.NoMusic) {
		if full, err := f.look(v.id); err == nil {
			v = full
		}
	} else if v.category == "" || f.rules.NoMusic && !learning[v.category] {
		if full, err := f.look(v.id); err == nil {
			v = full
		}
	}
	ok, why := f.rules.allows(v)
	if ok {
		return false
	}
	for _, k := range []string{"streamingData", "adPlacements", "adSlots", "playerAds", "captions", "storyboards", "heartbeatParams", "endscreen", "cards", "annotations"} {
		delete(p, k)
	}
	p["playabilityStatus"] = object{"status": "ERROR", "reason": why, "errorScreen": object{"playerErrorMessageRenderer": object{
		"reason": object{"simpleText": why}, "subreason": object{"simpleText": strings.TrimSpace("Askesis is on " + f.rules.Until)}}}}
	return true
}

// walk finds every player answer inside a bigger one.
func (f *filter) walk(v any) bool {
	changed := false
	switch v := v.(type) {
	case object:
		if v["playabilityStatus"] != nil || v["streamingData"] != nil {
			return f.judge(v)
		}
		for _, c := range v {
			changed = f.walk(c) || changed
		}
	case []any:
		for _, c := range v {
			changed = f.walk(c) || changed
		}
	}
	return changed
}

var initial = regexp.MustCompile(`ytInitialPlayerResponse\s*=\s*\{`)
var errUnreadable = errors.New("YouTube's answer can't be read")

func decode(b []byte) (any, int, error) {
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	var v any
	err := d.Decode(&v)
	return v, int(d.InputOffset()), err
}

func (f *filter) json(b []byte) ([]byte, error) {
	if !bytes.Contains(b, []byte(`"playabilityStatus"`)) && !bytes.Contains(b, []byte(`"streamingData"`)) {
		return b, nil
	}
	v, _, err := decode(b)
	if err != nil {
		return nil, errUnreadable
	}
	if !f.walk(v) {
		return b, nil
	}
	return json.Marshal(v)
}

// page does the same for the answer YouTube puts inside a web page.
func (f *filter) page(b []byte) ([]byte, error) {
	var out bytes.Buffer
	for {
		m := initial.FindIndex(b)
		if m == nil {
			break
		}
		start := m[1] - 1
		v, n, err := decode(b[start:])
		if err != nil {
			return nil, errUnreadable
		}
		out.Write(b[:start])
		if f.walk(v) {
			j, err := json.Marshal(v)
			if err != nil {
				return nil, err
			}
			out.Write(j)
		} else {
			out.Write(b[start : start+n])
		}
		b = b[start+n:]
	}
	out.Write(b)
	b = out.Bytes()
	if f.rules.Learning {
		if i := bytes.Index(b, []byte("</head>")); i >= 0 {
			b = append(append(append([]byte{}, b[:i]...), quiet...), b[i:]...)
		}
	}
	return b, nil
}

// The feeds you didn't ask for, gone while only learning is allowed. Search, playlists and subscriptions stay.
const quiet = `<style>
ytd-browse[page-subtype="home"] ytd-rich-grid-renderer,ytd-browse[page-subtype="home"] #chips-wrapper,
ytd-watch-flexy #related,ytd-reel-shelf-renderer,ytd-rich-shelf-renderer[is-shorts],grid-shelf-view-model:has(ytm-shorts-lockup-view-model),
grid-shelf-view-model:has(ytm-shorts-lockup-view-model-v2),ytd-guide-entry-renderer:has(a[href^="/shorts"]),
ytd-mini-guide-entry-renderer:has(a[href^="/shorts"]),ytd-guide-entry-renderer:has(a[title="Shorts"]),ytd-mini-guide-entry-renderer:has(a[title="Shorts"]),
.ytp-ce-element,.ytp-endscreen-content,.html5-endscreen,.ytp-videowall-still,.ytp-fullscreen-grid{display:none!important}
</style>`

// look asks YouTube about one video, in English and without your cookies.
func (f *filter) look(id string) (video, error) {
	if !regexp.MustCompile(`^[\w-]{6,20}$`).MatchString(id) {
		return video{}, errUnreadable
	}
	f.mu.Lock()
	v, ok := f.known[id]
	f.mu.Unlock()
	if ok {
		return v, nil
	}
	ctx, stop := context.WithTimeout(context.Background(), 8*time.Second)
	defer stop()
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://www.youtube.com/watch?hl=en&v="+url.QueryEscape(id), nil)
	req.Header.Set("Accept-Language", "en")
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36")
	res, err := f.client.Do(req)
	if err != nil {
		return v, err
	}
	defer res.Body.Close()
	b, err := io.ReadAll(io.LimitReader(res.Body, 16<<20))
	if err != nil {
		return v, err
	}
	m := initial.FindIndex(b)
	if m == nil {
		return v, errUnreadable
	}
	p, _, err := decode(b[m[1]-1:])
	if err != nil {
		return v, errUnreadable
	}
	if o, ok := p.(object); ok {
		v = describe(o)
	}
	if v.id != id || v.category == "" {
		return video{}, errUnreadable
	}
	f.mu.Lock()
	if len(f.known) > 5000 {
		f.known = map[string]video{}
	}
	f.known[id] = v
	f.mu.Unlock()
	return v, nil
}

// ------------------------------------------------------------------------------------- the way through

func (f *filter) modify(res *http.Response) error {
	res.Header.Del("Alt-Svc") // or the browser would try to go around, over QUIC
	if !f.rules.Learning && !f.rules.NoMusic || res.Body == nil || res.Request.Method == "HEAD" {
		return nil
	}
	kind, _, _ := strings.Cut(strings.ToLower(res.Header.Get("Content-Type")), ";")
	path := res.Request.URL.Path
	var fix func([]byte) ([]byte, error)
	switch {
	case kind == "text/html":
		fix = f.page
	case kind == "application/json":
		fix = f.json
	case strings.HasPrefix(path, "/youtubei/v1/player"), strings.HasPrefix(path, "/youtubei/v1/get_watch"), strings.HasPrefix(path, "/youtubei/v1/reel"):
		if res.StatusCode == 200 {
			return errUnreadable // a video in a format that can't be checked
		}
		return nil
	default:
		return nil
	}
	b, err := io.ReadAll(io.LimitReader(res.Body, 64<<20))
	res.Body.Close()
	if err != nil {
		return err
	}
	if b, err = fix(b); err != nil {
		return err
	}
	res.Body = io.NopCloser(bytes.NewReader(b))
	res.ContentLength = int64(len(b))
	res.TransferEncoding = nil
	res.Header.Set("Content-Length", strconv.Itoa(len(b)))
	res.Header.Del("Content-Encoding")
	res.Header.Del("Etag")
	return nil
}

func newHandler(r rules, dial func(context.Context, string, string) (net.Conn, error), roots *x509.CertPool) http.Handler {
	t := &http.Transport{DialContext: dial, ForceAttemptHTTP2: true, MaxIdleConnsPerHost: 32, IdleConnTimeout: 90 * time.Second,
		TLSHandshakeTimeout: 10 * time.Second, TLSClientConfig: &tls.Config{RootCAs: roots}}
	f := &filter{rules: r, client: &http.Client{Transport: t}, known: map[string]video{}}
	proxy := &httputil.ReverseProxy{
		Transport: t, FlushInterval: -1, ErrorLog: log.New(io.Discard, "", 0), ModifyResponse: f.modify,
		Rewrite: func(p *httputil.ProxyRequest) {
			p.Out.URL.Scheme, p.Out.URL.Host, p.Out.Host = "https", hostOnly(p.In.Host), hostOnly(p.In.Host)
			p.Out.Header.Del("Accept-Encoding") // the transport asks for gzip and unpacks it itself
		},
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			why := "YouTube can't be reached right now."
			if errors.Is(err, errUnreadable) {
				why = "This couldn't be checked, so it stays closed."
			}
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.WriteHeader(http.StatusBadGateway)
			fmt.Fprintf(w, `<!doctype html><title>Askesis</title><body style="font:18px -apple-system;text-align:center;margin-top:20vh;color:#333"><h1>Askesis</h1><p>%s</p>`, html.EscapeString(why))
		},
	}
	return http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if !hosts[hostOnly(req.Host)] {
			http.Error(w, "Only YouTube goes through here.", http.StatusMisdirectedRequest)
			return
		}
		if id, ok := strings.CutPrefix(req.URL.Path, "/shorts/"); ok && r.Learning && req.Method == "GET" {
			http.Redirect(w, req, "/watch?v="+url.QueryEscape(strings.Trim(id, "/")), http.StatusFound)
			return
		}
		proxy.ServeHTTP(w, req)
	})
}

func hostOnly(h string) string {
	if n, _, err := net.SplitHostPort(h); err == nil {
		h = n
	}
	return strings.ToLower(h)
}

func listeners(fds, listen string) ([]net.Listener, error) {
	var ls []net.Listener
	for _, n := range strings.FieldsFunc(fds, func(r rune) bool { return r == ',' }) {
		fd, err := strconv.Atoi(n)
		if err != nil {
			return nil, err
		}
		l, err := net.FileListener(os.NewFile(uintptr(fd), "socket"))
		if err != nil {
			return nil, err
		}
		ls = append(ls, l)
	}
	if listen != "" {
		l, err := net.Listen("tcp", listen)
		if err != nil {
			return nil, err
		}
		ls = append(ls, l)
	}
	if len(ls) == 0 {
		return nil, errors.New("nothing to listen on")
	}
	return ls, nil
}

func serve(args []string) error {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	fds := fs.String("fds", "", "already open listening sockets, like 3,4")
	listen := fs.String("listen", "", "an address to listen on instead (tests)")
	fs.Parse(args)
	in := bufio.NewReaderSize(os.Stdin, 1<<20)
	line, err := in.ReadBytes('\n')
	if err != nil {
		return err
	}
	var c config
	if err := json.Unmarshal(line, &c); err != nil {
		return err
	}
	pair, err := tls.X509KeyPair([]byte(c.Cert), []byte(c.Key))
	if err != nil {
		return err
	}
	ls, err := listeners(*fds, *listen)
	if err != nil {
		return err
	}
	d := &net.Dialer{Timeout: 10 * time.Second}
	// macOS's own list of authorities, from its file: it doesn't include the certificate made here, or any other added one.
	var roots *x509.CertPool
	if b, err := os.ReadFile("/etc/ssl/cert.pem"); err == nil {
		if p := x509.NewCertPool(); p.AppendCertsFromPEM(b) {
			roots = p
		}
	}
	h := newHandler(c.Rules, func(ctx context.Context, _, _ string) (net.Conn, error) { return d.DialContext(ctx, "tcp", upstream) }, roots)
	s := &http.Server{Handler: h, TLSConfig: &tls.Config{Certificates: []tls.Certificate{pair}}, ReadHeaderTimeout: 20 * time.Second,
		IdleTimeout: 2 * time.Minute, ErrorLog: log.New(io.Discard, "", 0)}
	failed := make(chan error, len(ls)+1)
	for _, l := range ls {
		go func() { failed <- s.ServeTLS(l, "", "") }()
	}
	go func() { io.Copy(io.Discard, in); failed <- nil }() // whoever started this is gone
	fmt.Println("ready")
	return <-failed
}

// ------------------------------------------------------------------------------------- the certificate

func makeCert(dir string) error {
	names := []string{"youtube.com", "youtube-nocookie.com"}
	serial := func() *big.Int { n, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 120)); return n }
	from, to := time.Now().Add(-24*time.Hour), time.Now().Add(800*24*time.Hour) // Apple's limit is 825 days
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	ca := &x509.Certificate{SerialNumber: serial(), Subject: pkix.Name{CommonName: "Askesis YouTube filter (this Mac only)"}, NotBefore: from, NotAfter: to,
		IsCA: true, BasicConstraintsValid: true, MaxPathLenZero: true, KeyUsage: x509.KeyUsageCertSign,
		PermittedDNSDomainsCritical: true, PermittedDNSDomains: names}
	caDER, err := x509.CreateCertificate(rand.Reader, ca, ca, &caKey.PublicKey, caKey)
	if err != nil {
		return err
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	leaf := &x509.Certificate{SerialNumber: serial(), Subject: pkix.Name{CommonName: "youtube.com"}, NotBefore: from, NotAfter: to,
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, BasicConstraintsValid: true,
		DNSNames: []string{"youtube.com", "*.youtube.com", "youtube-nocookie.com", "*.youtube-nocookie.com"}}
	if ca, err = x509.ParseCertificate(caDER); err != nil {
		return err
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leaf, ca, &key.PublicKey, caKey)
	if err != nil {
		return err
	} // caKey is never written anywhere: nobody can sign anything else with it
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	block := func(kind string, der []byte) []byte { return pem.EncodeToMemory(&pem.Block{Type: kind, Bytes: der}) }
	for _, f := range []struct {
		name string
		mode os.FileMode
		data []byte
	}{{"root.pem", 0o644, block("CERTIFICATE", caDER)}, {"youtube.pem", 0o644, append(block("CERTIFICATE", leafDER), block("CERTIFICATE", caDER)...)}, {"youtube.key", 0o600, block("PRIVATE KEY", keyDER)}} {
		p := filepath.Join(dir, f.name)
		os.Remove(p)
		if err := os.WriteFile(p, f.data, f.mode); err != nil {
			return err
		}
	}
	return nil
}

func main() {
	var err error
	switch {
	case len(os.Args) == 3 && os.Args[1] == "cert":
		err = makeCert(os.Args[2])
	case len(os.Args) >= 2 && os.Args[1] == "serve":
		err = serve(os.Args[2:])
	case len(os.Args) >= 2 && os.Args[1] == "web":
		err = serveWeb(os.Args[2:])
	default:
		err = errors.New("usage: askesis-tube cert DIR | serve | web")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
