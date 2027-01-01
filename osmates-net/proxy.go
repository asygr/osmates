package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"sync"
	"time"

	"github.com/containers/gvisor-tap-vsock/pkg/types"
	"github.com/things-go/go-socks5/statute"
)

const (
	socks5Kind = "socks5"
	httpKind   = "http"

	proxyTimeout = 30 * time.Second
	proxyRecheck = 5 * time.Second
	// A server of another kind waits for more of what it takes for a request of its own.
	greetingTimeout = 5 * time.Second
	// What a proxy may put in front of a tunnel.
	responseLimit = 64 << 10
)

// As osmatesd writes it on descriptor 4. Its errors never hold a value of it.
type proxySettings struct {
	Kind     string `json:"kind"`
	Host     string `json:"host"`
	Port     uint16 `json:"port"`
	Username string `json:"username"`
	Password string `json:"password"`
}

func readProxySettings(source io.Reader) (*proxySettings, error) {
	var settings proxySettings
	if err := json.NewDecoder(source).Decode(&settings); err != nil {
		return nil, errors.New("the proxy's settings can't be read")
	}
	if settings.Kind != socks5Kind && settings.Kind != httpKind {
		return nil, errors.New("the proxy's kind is unknown")
	}
	if settings.Host == "" || settings.Port == 0 {
		return nil, errors.New("the proxy has no address")
	}
	if len(settings.Username) > 255 || len(settings.Password) > 255 {
		return nil, errors.New("the proxy's user name or password is too long")
	}
	return &settings, nil
}

// The worker reads these numbers.
type proxyState byte

const (
	proxyAnswers proxyState = iota
	proxyUnreachable
	proxyNotOfKind
	proxyRefusesSignIn
)

// Says what is wrong with the proxy itself; any other error is about the host the guest asked for.
type proxyError struct {
	state proxyState
	cause error
}

func (e *proxyError) Error() string { return e.cause.Error() }
func (e *proxyError) Unwrap() error { return e.cause }

func isTimeout(err error) bool {
	var timeout net.Error
	return errors.As(err, &timeout) && timeout.Timeout()
}

// Every connection that leaves the guest's network, through the proxy or not at all.
type proxy struct {
	settings proxySettings
	names    *names
	report   func(proxyState)

	lock  sync.Mutex
	state *proxyState
	// Whether a check got past the proxy's sign-in, and then whether it takes datagrams.
	checked, udp bool
}

func newProxy(settings proxySettings, names *names, report func(proxyState)) *proxy {
	return &proxy{settings: settings, names: names, report: report}
}

func (p *proxy) DialTCP(ctx context.Context, address string) (net.Conn, error) {
	target, err := p.names.target(address)
	if err != nil {
		return nil, err
	}
	conn, err := p.connect(ctx, target)
	p.note(err)
	return conn, err
}

func (p *proxy) connect(ctx context.Context, target string) (net.Conn, error) {
	return p.opened(ctx, func(conn *net.TCPConn) error {
		if p.settings.Kind == httpKind {
			return p.tunnel(conn, target)
		}
		_, err := p.request(conn, statute.CommandConnect, target)
		return err
	})
}

// The connection itself, not a wrapper, so that each way still closes alone.
func (p *proxy) opened(ctx context.Context, handshake func(*net.TCPConn) error) (*net.TCPConn, error) {
	ctx, cancel := context.WithTimeout(ctx, proxyTimeout)
	defer cancel()
	address := net.JoinHostPort(p.settings.Host, strconv.Itoa(int(p.settings.Port)))
	dialed, err := (&net.Dialer{}).DialContext(ctx, "tcp", address)
	if err != nil {
		return nil, &proxyError{proxyUnreachable, err}
	}
	conn := dialed.(*net.TCPConn)
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	if err := handshake(conn); err != nil {
		_ = conn.Close()
		return nil, err
	}
	_ = conn.SetDeadline(time.Time{})
	return conn, nil
}

func (p *proxy) note(err error) {
	state := proxyAnswers
	var problem *proxyError
	if errors.As(err, &problem) {
		state = problem.state
	}
	p.lock.Lock()
	defer p.lock.Unlock()
	if p.state != nil && *p.state == state {
		return
	}
	p.state = &state
	p.report(state)
}

func (p *proxy) needsCheck() bool {
	p.lock.Lock()
	defer p.lock.Unlock()
	return !p.checked || *p.state != proxyAnswers
}

// Finds out at the start whether the proxy takes what it is asked, and then, while it doesn't, whether it does again.
func (p *proxy) watch(ctx context.Context) {
	p.check(ctx)
	tick := time.NewTicker(proxyRecheck)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			if p.needsCheck() {
				p.check(ctx)
			}
		}
	}
}

func (p *proxy) check(ctx context.Context) {
	if p.settings.Kind == socks5Kind {
		control, _, err := p.associate(ctx)
		if err == nil {
			_ = control.Close()
		}
		var problem *proxyError
		p.lock.Lock()
		p.checked, p.udp = !errors.As(err, &problem), err == nil
		p.lock.Unlock()
		p.note(err)
		return
	}
	conn, err := p.opened(ctx, func(*net.TCPConn) error { return nil })
	if err == nil {
		_ = conn.Close()
		// Only a tunnel shows more than that the proxy is there, and a check has no host to ask for.
		p.lock.Lock()
		p.checked = true
		shown := p.state != nil && *p.state != proxyUnreachable
		p.lock.Unlock()
		if shown {
			return
		}
	}
	p.note(err)
}

// The worker's relays reach hosts as the guest does, and ask this program's own DNS at the gateway's address.
func (p *proxy) openForWorker(
	ctx context.Context, configuration *types.Configuration,
) func(netip.AddrPort, net.Conn) {
	gateway := netip.MustParseAddr(configuration.GatewayIP)
	return func(address netip.AddrPort, worker net.Conn) {
		if address == netip.AddrPortFrom(gateway, 53) {
			p.names.serve(worker)
			return
		}
		conn, err := p.DialTCP(ctx, address.String())
		if err != nil {
			_ = worker.Close()
			return
		}
		splice(conn, worker)
	}
}

// SOCKS5

func (p *proxy) request(conn *net.TCPConn, command byte, target string) (*statute.Reply, error) {
	methods := []byte{statute.MethodNoAuth}
	if p.settings.Username != "" {
		methods = append(methods, statute.MethodUserPassAuth)
	}
	chosen, err := p.greet(conn, methods)
	if err != nil {
		return nil, &proxyError{proxyNotOfKind, err}
	}
	_ = conn.SetReadDeadline(time.Now().Add(proxyTimeout))
	switch {
	case chosen.Method == statute.MethodNoAuth:
	case chosen.Method == statute.MethodUserPassAuth && p.settings.Username != "":
		if err := p.signIn(conn); err != nil {
			return nil, err
		}
	default:
		return nil, &proxyError{proxyRefusesSignIn, statute.ErrNoSupportedAuth}
	}
	destination, err := statute.ParseAddrSpec(target)
	if err != nil {
		return nil, err
	}
	request := statute.Request{Version: statute.VersionSocks5, Command: command, DstAddr: destination}
	if _, err := conn.Write(request.Bytes()); err != nil {
		return nil, err
	}
	// A proxy still trying the host, or one that closes instead of saying why, is a proxy all the same.
	reply, err := statute.ParseReply(conn)
	if err != nil {
		return nil, err
	}
	if reply.Response != statute.RepSuccess {
		return nil, fmt.Errorf("the SOCKS5 proxy answered %d", reply.Response)
	}
	return &reply, nil
}

func (p *proxy) greet(conn *net.TCPConn, methods []byte) (reply statute.MethodReply, err error) {
	_ = conn.SetReadDeadline(time.Now().Add(greetingTimeout))
	if _, err = conn.Write(statute.NewMethodRequest(statute.VersionSocks5, methods).Bytes()); err != nil {
		return reply, err
	}
	reply, err = statute.ParseMethodReply(conn)
	if err == nil && reply.Ver != statute.VersionSocks5 {
		err = statute.ErrNotSupportVersion
	}
	return reply, err
}

func (p *proxy) signIn(conn *net.TCPConn) error {
	request := statute.NewUserPassRequest(
		statute.UserPassAuthVersion, []byte(p.settings.Username), []byte(p.settings.Password))
	if _, err := conn.Write(request.Bytes()); err != nil {
		return &proxyError{proxyUnreachable, err}
	}
	reply, err := statute.ParseUserPassReply(conn)
	if isTimeout(err) {
		return &proxyError{proxyUnreachable, err}
	}
	// A server may close instead of answering (RFC 1929 2).
	if err != nil || reply.Status != statute.AuthSuccess {
		return &proxyError{proxyRefusesSignIn, statute.ErrUserAuthFailed}
	}
	return nil
}

// Its relay works for as long as the connection it was asked on is open (RFC 1928 7).
func (p *proxy) associate(ctx context.Context) (*net.TCPConn, *net.UDPAddr, error) {
	var relay *net.UDPAddr
	control, err := p.opened(ctx, func(conn *net.TCPConn) error {
		reply, err := p.request(conn, statute.CommandAssociate, "0.0.0.0:0")
		if err != nil {
			return err
		}
		relay = &net.UDPAddr{IP: reply.BndAddr.IP, Port: reply.BndAddr.Port}
		// A name or no address stands for the proxy's own.
		if len(relay.IP) == 0 || relay.IP.IsUnspecified() {
			relay.IP = conn.RemoteAddr().(*net.TCPAddr).IP
		}
		return nil
	})
	return control, relay, err
}

// False until the proxy took an association, and for HTTP, which carries none.
func (p *proxy) ForwardsUDP() bool {
	p.lock.Lock()
	defer p.lock.Unlock()
	return p.udp
}

func (p *proxy) DialUDP(ctx context.Context, address string) (net.Conn, error) {
	target, err := p.names.target(address)
	if err != nil {
		return nil, err
	}
	header, err := statute.NewDatagram(target, nil)
	if err != nil {
		return nil, err
	}
	control, relay, err := p.associate(ctx)
	p.note(err)
	if err != nil {
		return nil, err
	}
	datagrams, err := net.DialUDP("udp", nil, relay)
	if err != nil {
		_ = control.Close()
		return nil, err
	}
	go func() {
		_, _ = io.Copy(io.Discard, control)
		_ = datagrams.Close()
	}()
	return &association{UDPConn: datagrams, control: control, header: header.Header()}, nil
}

// Datagrams to one host through the proxy's relay.
type association struct {
	*net.UDPConn
	control *net.TCPConn
	header  []byte
	inbound []byte
}

func (a *association) Read(data []byte) (int, error) {
	if a.inbound == nil {
		a.inbound = make([]byte, 1<<16)
	}
	for {
		count, err := a.UDPConn.Read(a.inbound)
		if err != nil {
			return 0, err
		}
		// A client without reassembly drops fragments (RFC 1928 7).
		datagram, err := statute.ParseDatagram(a.inbound[:count])
		if err != nil || datagram.Frag != 0 {
			continue
		}
		return copy(data, datagram.Data), nil
	}
}

func (a *association) Write(data []byte) (int, error) {
	if _, err := a.UDPConn.Write(append(a.header[:len(a.header):len(a.header)], data...)); err != nil {
		return 0, err
	}
	return len(data), nil
}

func (a *association) Close() error {
	_ = a.control.Close()
	return a.UDPConn.Close()
}

// HTTP CONNECT (RFC 9110 9.3.6)

func (p *proxy) tunnel(conn *net.TCPConn, target string) error {
	request := &http.Request{
		Method: http.MethodConnect, URL: &url.URL{Opaque: target}, Host: target,
		// Without a value of its own Go names itself.
		Header: http.Header{"User-Agent": {""}},
	}
	if p.settings.Username != "" {
		credentials := p.settings.Username + ":" + p.settings.Password
		request.Header.Set("Proxy-Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte(credentials)))
	}
	if err := request.Write(conn); err != nil {
		return err
	}
	// A byte at a time, so that nothing of what the tunnel carries is read with the response's head.
	head := bufio.NewReader(io.LimitReader(byteReader{conn}, responseLimit))
	for {
		response, err := http.ReadResponse(head, request)
		// A proxy still trying the host is a proxy all the same.
		if isTimeout(err) {
			return err
		}
		if err != nil {
			return &proxyError{proxyNotOfKind, err}
		}
		switch code := response.StatusCode; {
		case code >= 100 && code < 200:
			continue
		case code >= 200 && code < 300:
			return nil
		case code == http.StatusProxyAuthRequired:
			return &proxyError{proxyRefusesSignIn, errors.New(response.Status)}
		// A web server, which makes no tunnels.
		case code == http.StatusMethodNotAllowed || code == http.StatusNotImplemented:
			return &proxyError{proxyNotOfKind, errors.New(response.Status)}
		default:
			return errors.New(response.Status)
		}
	}
}

type byteReader struct{ source io.Reader }

func (r byteReader) Read(bytes []byte) (int, error) {
	return r.source.Read(bytes[:min(1, len(bytes))])
}
