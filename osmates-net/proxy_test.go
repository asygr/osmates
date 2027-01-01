package main

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/miekg/dns"
	"github.com/things-go/go-socks5"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
)

// What a test's proxy was asked for, and the echo server it reaches for every host.
type proxyLog struct {
	lock  sync.Mutex
	asked []string
	echo  string
}

func (l *proxyLog) add(entry string) {
	l.lock.Lock()
	defer l.lock.Unlock()
	l.asked = append(l.asked, entry)
}

func (l *proxyLog) has(entry string) bool {
	l.lock.Lock()
	defer l.lock.Unlock()
	for _, asked := range l.asked {
		if asked == entry {
			return true
		}
	}
	return false
}

func (l *proxyLog) expect(t *testing.T, entry string) {
	t.Helper()
	if !l.has(entry) {
		t.Fatalf("the proxy was asked for %q, not %q", l.asked, entry)
	}
}

// The name goes on as it came: the proxy is the one that resolves it.
func (l *proxyLog) Resolve(ctx context.Context, name string) (context.Context, net.IP, error) {
	l.add("name " + name)
	return ctx, net.ParseIP("203.0.113.10"), nil
}

func (l *proxyLog) dial(_ context.Context, network, address string) (net.Conn, error) {
	l.add(network + " " + address)
	if strings.HasSuffix(address, ":81") {
		return nil, syscall.ECONNREFUSED
	}
	return net.Dial(network, l.echo)
}

// TCP and UDP on one port.
func echoServer(t *testing.T) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	datagrams, err := net.ListenPacket("udp", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = listener.Close(), datagrams.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				_, _ = io.Copy(conn, conn)
				_ = conn.Close()
			}()
		}
	}()
	go func() {
		bytes := make([]byte, 2048)
		for {
			count, from, err := datagrams.ReadFrom(bytes)
			if err != nil {
				return
			}
			_, _ = datagrams.WriteTo(bytes[:count], from)
		}
	}()
	return listener.Addr().String()
}

func listen(t *testing.T, serve func(net.Listener)) (string, uint16) {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go serve(listener)
	address := listener.Addr().(*net.TCPAddr)
	return address.IP.String(), uint16(address.Port)
}

func socksProxy(t *testing.T, options ...socks5.Option) (*proxyLog, *proxySettings) {
	t.Helper()
	asked := &proxyLog{echo: echoServer(t)}
	server := socks5.NewServer(append([]socks5.Option{
		socks5.WithResolver(asked), socks5.WithDial(asked.dial), socks5.WithLogger(socks5.NewLogger(log.New(io.Discard, "", 0))),
	}, options...)...)
	host, port := listen(t, func(listener net.Listener) { _ = server.Serve(listener) })
	return asked, &proxySettings{Kind: socks5Kind, Host: host, Port: port}
}

func connectProxy(t *testing.T, username, password string) (*proxyLog, *proxySettings) {
	t.Helper()
	asked := &proxyLog{echo: echoServer(t)}
	wanted := ""
	if username != "" {
		wanted = "Basic " + base64.StdEncoding.EncodeToString([]byte(username+":"+password))
	}
	handler := http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.Header.Get("Proxy-Authorization") != wanted {
			writer.WriteHeader(http.StatusProxyAuthRequired)
			return
		}
		target, err := asked.dial(request.Context(), "tcp", request.Host)
		if err != nil {
			writer.WriteHeader(http.StatusBadGateway)
			return
		}
		client, _, err := writer.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		// A server that speaks first may have its bytes in the segment of the response.
		_, _ = client.Write([]byte("HTTP/1.1 200 Connection established\r\nX-Proxy: one\r\n\r\nhello "))
		go splice(target, client)
	})
	host, port := listen(t, func(listener net.Listener) { _ = http.Serve(listener, handler) })
	return asked, &proxySettings{Kind: httpKind, Host: host, Port: port, Username: username, Password: password}
}

func (r *running) expectState(t *testing.T, wanted proxyState) {
	t.Helper()
	bytes := make([]byte, 20)
	_ = r.worker.SetReadDeadline(time.Now().Add(10 * time.Second))
	if _, err := io.ReadFull(r.worker, bytes); err != nil {
		t.Fatal(err)
	}
	if bytes[0] != proxied || proxyState(bytes[1]) != wanted {
		t.Fatalf("message %v, not the proxy's state %d", bytes[:2], wanted)
	}
}

func (r *running) resolve(t *testing.T, name string, kind uint16) *dns.Msg {
	t.Helper()
	server := tcpip.FullAddress{NIC: 1, Addr: address(testAddresses.gateway), Port: 53}
	conn, err := gonet.DialUDP(r.guest, nil, &server, ipv4.ProtocolNumber)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	answer, _, err := (&dns.Client{Timeout: 10 * time.Second}).ExchangeWithConn(
		new(dns.Msg).SetQuestion(dns.Fqdn(name), kind), &dns.Conn{Conn: conn})
	if err != nil {
		t.Fatal(err)
	}
	return answer
}

func (r *running) mapped(t *testing.T, name string) string {
	t.Helper()
	answer := r.resolve(t, name, dns.TypeA)
	if len(answer.Answer) != 1 {
		t.Fatalf("%s gave %v", name, answer)
	}
	given, _ := netip.AddrFromSlice(answer.Answer[0].(*dns.A).A.To4())
	if !nameRange.Contains(given) {
		t.Fatalf("%s has %s, which the proxy did not give", name, given)
	}
	return given.String()
}

func expectEcho(t *testing.T, conn net.Conn, greeting string) {
	t.Helper()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	_, _ = conn.Write([]byte("question"))
	if half, ok := conn.(interface{ CloseWrite() error }); ok {
		_ = half.CloseWrite()
	}
	answer := make([]byte, len(greeting)+len("question"))
	if _, err := io.ReadFull(conn, answer); err != nil || string(answer) != greeting+"question" {
		t.Fatalf("%q, %v", answer, err)
	}
}

func TestSendsTheGuestsConnectionsToTheProxy(t *testing.T) {
	socks, socksSettings := socksProxy(t, socks5.WithCredential(socks5.StaticCredentials{"guest": "secret"}))
	socksSettings.Username, socksSettings.Password = "guest", "secret"
	connect, connectSettings := connectProxy(t, "guest", "se:cret")
	for _, test := range []struct {
		settings   *proxySettings
		asked      *proxyLog
		named      string
		greeting   string
		unresolved bool
	}{
		{socksSettings, socks, "name www.example.com", "", false},
		{connectSettings, connect, "tcp www.example.com:443", "hello ", true},
	} {
		t.Run(test.settings.Kind, func(t *testing.T) {
			r := startBehind(t, test.settings)
			r.expectState(t, proxyAnswers)
			for host, asked := range map[string]string{
				r.mapped(t, "WWW.Example.com"): test.named,
				"203.0.113.7":                  "tcp 203.0.113.7:443",
				"2001:db8::7":                  "tcp [2001:db8::7]:443",
			} {
				conn, err := r.dial(t, host, 443)
				if err != nil {
					t.Fatal(err)
				}
				expectEcho(t, conn, test.greeting)
				_ = conn.Close()
				test.asked.expect(t, asked)
			}
			// The host refuses; the proxy is fine.
			if _, err := r.dial(t, "203.0.113.7", 81); err == nil || !strings.Contains(err.Error(), "refused") {
				t.Fatalf("a refused host gave %v", err)
			}
			_ = r.worker.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
			if _, err := r.worker.Read(make([]byte, 20)); !os.IsTimeout(err) {
				t.Fatalf("a refused host changed the proxy's state: %v", err)
			}
		})
	}
}

// The same guest address reaches the same listeners in TestOpensTheGuestsConnectionFromTheMac, without a proxy.
func TestOpensNothingFromTheMacWhenTheProxyIsDown(t *testing.T) {
	target, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	datagrams, err := net.ListenPacket("udp", target.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer datagrams.Close()
	reached := make(chan string, 2)
	go func() {
		if conn, err := target.Accept(); err == nil {
			reached <- "TCP"
			_ = conn.Close()
		}
	}()
	go func() {
		if _, _, err := datagrams.ReadFrom(make([]byte, 16)); err == nil {
			reached <- "UDP"
		}
	}()
	closed, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	down := closed.Addr().(*net.TCPAddr)
	_ = closed.Close()
	port := uint16(target.Addr().(*net.TCPAddr).Port)
	for _, kind := range []string{socks5Kind, httpKind} {
		r := startBehind(t, &proxySettings{Kind: kind, Host: "127.0.0.1", Port: uint16(down.Port)})
		r.expectState(t, proxyUnreachable)
		if _, err := r.dial(t, loopback, port); err == nil || !strings.Contains(err.Error(), "refused") {
			t.Fatalf("%s: TCP gave %v", kind, err)
		}
		if err := r.datagram(t, loopback, port); err == nil || !strings.Contains(err.Error(), "refused") {
			t.Fatalf("%s: UDP gave %v", kind, err)
		}
	}
	select {
	case how := <-reached:
		t.Fatalf("%s left without the proxy", how)
	case <-time.After(300 * time.Millisecond):
	}
}

// Sends one datagram and waits for its echo.
func (r *running) datagram(t *testing.T, host string, port uint16) error {
	t.Helper()
	conn, err := gonet.DialUDP(r.guest, nil, &tcpip.FullAddress{NIC: 1, Addr: address(host), Port: port}, ipv4.ProtocolNumber)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	bytes := make([]byte, 16)
	// An ICMP error doesn't wake a waiting read; the next read or write returns it.
	for range 50 {
		if _, err := conn.Write([]byte("question")); err != nil {
			return err
		}
		_ = conn.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
		count, err := conn.Read(bytes)
		if err == nil && string(bytes[:count]) != "question" {
			return errors.New(string(bytes[:count]))
		}
		if err == nil || !os.IsTimeout(err) {
			return err
		}
	}
	return errors.New("no answer")
}

// broadcasthost is in the Mac's /etc/hosts, and nothing resolves .invalid.
func TestNamesNeverReachTheMacsResolver(t *testing.T) {
	_, settings := socksProxy(t)
	r := startBehind(t, settings)
	if _, err := net.LookupHost("broadcasthost"); err != nil {
		t.Skip("this Mac has no broadcasthost")
	}
	first := r.mapped(t, "broadcasthost")
	if second := r.mapped(t, "nobody.invalid"); second == first {
		t.Fatal("two names have one address")
	}
	if again := r.mapped(t, "BROADCASThost"); again != first {
		t.Fatalf("%s, then %s", first, again)
	}
	for _, kind := range []uint16{dns.TypeAAAA, dns.TypeHTTPS, dns.TypeTXT, dns.TypeSOA} {
		answer := r.resolve(t, "broadcasthost", kind)
		if answer.Rcode != dns.RcodeSuccess || len(answer.Answer)+len(answer.Ns) != 0 {
			t.Fatalf("type %d gave %v", kind, answer)
		}
	}
	if answer := r.resolve(t, ".", dns.TypeNS); answer.Rcode != dns.RcodeSuccess || len(answer.Answer) != 0 {
		t.Fatalf("the root gave %v", answer)
	}
	for _, name := range []string{"10.0.0.5", "10.5", "0x7f000001", "2130706433", "a.0x10", "localhost", "a.localhost", "a\\013b.com", "a\\032b.com"} {
		if answer := r.resolve(t, name, dns.TypeA); answer.Rcode != dns.RcodeNameError {
			t.Fatalf("%s gave %v", name, answer)
		}
	}
}

func TestRefusesAnAddressNoNameHas(t *testing.T) {
	asked, settings := socksProxy(t)
	r := startBehind(t, settings)
	r.expectState(t, proxyAnswers)
	if _, err := r.dial(t, "198.18.5.5", 443); err == nil || !strings.Contains(err.Error(), "refused") {
		t.Fatalf("%v", err)
	}
	if len(asked.asked) != 0 {
		t.Fatalf("the proxy was asked for %v", asked.asked)
	}
}

func TestSaysTheProxyRefusesTheSignIn(t *testing.T) {
	_, socks := socksProxy(t, socks5.WithCredential(socks5.StaticCredentials{"guest": "secret"}))
	r := startBehind(t, socks)
	r.expectState(t, proxyRefusesSignIn)
	wrong := *socks
	wrong.Username, wrong.Password = "guest", "wrong"
	r = startBehind(t, &wrong)
	r.expectState(t, proxyRefusesSignIn)
	if _, err := r.dial(t, "203.0.113.7", 443); err == nil {
		t.Fatal("connected without a sign-in")
	}

	_, connect := connectProxy(t, "guest", "secret")
	connect.Password = "wrong"
	r = startBehind(t, connect)
	r.expectState(t, proxyAnswers)
	if _, err := r.dial(t, "203.0.113.7", 443); err == nil {
		t.Fatal("connected without a sign-in")
	}
	r.expectState(t, proxyRefusesSignIn)
}

func TestSaysTheServerIsNoProxyOfTheKind(t *testing.T) {
	_, settings := connectProxy(t, "", "")
	settings.Kind = socks5Kind
	r := startBehind(t, settings)
	r.expectState(t, proxyNotOfKind)

	// What a SOCKS server does once the first byte is no version it speaks.
	host, port := listen(t, func(listener net.Listener) {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			_, _ = conn.Read(make([]byte, 1))
			_ = conn.Close()
		}
	})
	r = startBehind(t, &proxySettings{Kind: httpKind, Host: host, Port: port})
	r.expectState(t, proxyAnswers)
	if _, err := r.dial(t, "203.0.113.7", 443); err == nil {
		t.Fatal("connected")
	}
	r.expectState(t, proxyNotOfKind)
}

func TestForwardsDatagramsOnlyWhereTheProxyTakesThem(t *testing.T) {
	asked, settings := socksProxy(t)
	r := startBehind(t, settings)
	r.expectState(t, proxyAnswers)
	if err := r.datagram(t, r.mapped(t, "time.example.com"), 123); err != nil {
		t.Fatal(err)
	}
	asked.expect(t, "udp time.example.com:123")

	_, refusing := socksProxy(t, socks5.WithRule(&socks5.PermitCommand{EnableConnect: true}))
	_, connect := connectProxy(t, "", "")
	for _, settings := range []*proxySettings{refusing, connect} {
		r := startBehind(t, settings)
		r.expectState(t, proxyAnswers)
		if err := r.datagram(t, "203.0.113.7", 123); err == nil || !strings.Contains(err.Error(), "refused") {
			t.Fatalf("%s: %v", settings.Kind, err)
		}
	}
}

func TestComesBackWithTheProxy(t *testing.T) {
	reserved, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	address := reserved.Addr().(*net.TCPAddr)
	_ = reserved.Close()
	r := startBehind(t, &proxySettings{Kind: socks5Kind, Host: "127.0.0.1", Port: uint16(address.Port)})
	r.expectState(t, proxyUnreachable)
	listener, err := net.Listen("tcp", address.String())
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	asked := &proxyLog{echo: echoServer(t)}
	server := socks5.NewServer(socks5.WithResolver(asked), socks5.WithDial(asked.dial))
	go func() { _ = server.Serve(listener) }()
	r.expectState(t, proxyAnswers)
	if err := r.datagram(t, "203.0.113.7", 123); err != nil {
		t.Fatal(err)
	}
}

// The worker's own connections

func (r *running) open(t *testing.T, host string, port uint16) net.Conn {
	t.Helper()
	ours, theirs := pair(t, syscall.SOCK_STREAM)
	bytes := make([]byte, 20)
	bytes[0], bytes[1] = dial, 4
	binary.BigEndian.PutUint16(bytes[2:], port)
	copy(bytes[4:], net.ParseIP(host).To4())
	if _, _, err := r.worker.WriteMsgUnix(bytes, syscall.UnixRights(int(theirs.Fd())), nil); err != nil {
		t.Fatal(err)
	}
	if kind, _, _, _ := r.receive(t); kind != held {
		t.Fatalf("message %d, not that the program holds the socket", kind)
	}
	_ = theirs.Close()
	conn, err := net.FileConn(ours)
	if err != nil {
		t.Fatal(err)
	}
	_ = ours.Close()
	return conn
}

func TestOpensTheWorkersConnectionsThroughTheProxy(t *testing.T) {
	asked, settings := socksProxy(t)
	r := startBehind(t, settings)
	r.expectState(t, proxyAnswers)
	messages := &dns.Conn{Conn: r.open(t, testAddresses.gateway, 53)}
	_ = messages.SetDeadline(time.Now().Add(10 * time.Second))
	var given string
	for range 2 {
		if err := messages.WriteMsg(new(dns.Msg).SetQuestion("www.example.com.", dns.TypeA)); err != nil {
			t.Fatal(err)
		}
		answer, err := messages.ReadMsg()
		if err != nil || len(answer.Answer) != 1 {
			t.Fatalf("%v, %v", answer, err)
		}
		given = answer.Answer[0].(*dns.A).A.String()
	}
	_ = messages.Close()
	expectEcho(t, r.open(t, given, 80), "")
	asked.expect(t, "name www.example.com")

	refused := r.open(t, "203.0.113.7", 81)
	_ = refused.SetReadDeadline(time.Now().Add(10 * time.Second))
	if _, err := refused.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("a refused host gave %v", err)
	}
}

func TestOpensNothingForTheWorkerWithoutAProxy(t *testing.T) {
	r := start(t)
	conn := r.open(t, "127.0.0.1", 9)
	_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	if _, err := conn.Read(make([]byte, 1)); err != io.EOF {
		t.Fatal(err)
	}
}

// Names and settings

func TestNamesKeepTheirAddressAndGiveUpTheOldest(t *testing.T) {
	first, second := newNames(2), newNames(2)
	a := first.address("a.example")
	if second.address("b.example"); second.address("a.example") != a {
		t.Fatal("a successor gives a name another address")
	}
	b := first.address("b.example")
	_, _ = first.host(a)
	first.address("c.example")
	if host, err := first.host(a); err != nil || host != "a.example" {
		t.Fatalf("%q, %v", host, err)
	}
	if _, err := first.host(b); !errors.Is(err, errUnknownName) {
		t.Fatalf("the least recently used name is still there: %v", err)
	}
}

func TestReadsTheSettingsWithoutRepeatingThem(t *testing.T) {
	settings, err := readProxySettings(strings.NewReader(
		`{"kind":"socks5","host":"proxy.example","port":1080,"username":"guest","password":"secret"}`))
	if err != nil || *settings != (proxySettings{socks5Kind, "proxy.example", 1080, "guest", "secret"}) {
		t.Fatalf("%v, %v", settings, err)
	}
	for _, text := range []string{
		``, `{"kind":"socks4","host":"secret","port":1}`, `{"kind":"http","host":"","port":1,"password":"secret"}`,
		`{"kind":"http","host":"a","port":"secret"}`, `{"kind":"http","host":"a","port":1,"password":"` + strings.Repeat("secret", 50) + `"}`,
	} {
		if _, err := readProxySettings(strings.NewReader(text)); err == nil || strings.Contains(err.Error(), "secret") {
			t.Fatalf("%s gave %v", text, err)
		}
	}
}
