// osmates-net is a machine's VPN Compatible network: it ends the guest's connections in a TCP/IP stack of its own and
// opens them again with the Mac's sockets, so they take the route every Mac app's take.
//
// Standard input is the datagram socket the guest's Ethernet frames cross. Descriptor 3 is a stream to the worker, for
// the connections its filter diverted, and, with a proxy, the ones the worker opens for them. The program ends when
// either one does. With -proxy, descriptor 4 has the proxy's settings, and nothing leaves but through it.
package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"net"
	"os"

	"github.com/containers/gvisor-tap-vsock/pkg/types"
	"github.com/containers/gvisor-tap-vsock/pkg/virtualnetwork"
	"github.com/sirupsen/logrus"
)

func main() {
	var addresses addresses
	flag.StringVar(&addresses.subnet, "subnet", "", "the guest's IPv4 network")
	flag.StringVar(&addresses.gateway, "gateway", "", "the gateway's IPv4 address")
	flag.StringVar(&addresses.guest, "guest", "", "the guest's IPv4 address")
	flag.StringVar(&addresses.subnet6, "subnet6", "", "the guest's IPv6 network")
	flag.StringVar(&addresses.gateway6, "gateway6", "", "the gateway's IPv6 address")
	flag.StringVar(&addresses.gatewayMAC, "gateway-mac", "", "the gateway's MAC address")
	flag.StringVar(&addresses.guestMAC, "guest-mac", "", "the guest's MAC address")
	proxied := flag.Bool("proxy", false, "read a proxy's settings from descriptor 4")
	flag.Parse()
	// The library logs what a guest sends it.
	logrus.SetOutput(io.Discard)
	var settings *proxySettings
	if *proxied {
		source := os.NewFile(4, "proxy")
		read, err := readProxySettings(source)
		_ = source.Close()
		exit(err)
		settings = read
	}
	exit(run(addresses.configuration(), settings, os.Stdin, os.NewFile(3, "worker")))
}

func exit(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

type addresses struct {
	subnet, gateway, guest, subnet6, gateway6, gatewayMAC, guestMAC string
}

func (a addresses) configuration() *types.Configuration {
	return &types.Configuration{
		MTU:               1500,
		Subnet:            a.subnet,
		GatewayIP:         a.gateway,
		DeviceIP:          a.guest,
		GatewayMacAddress: a.gatewayMAC,
		DHCPStaticLeases:  map[string]string{a.guest: a.guestMAC},
		EnableIPv6:        true,
		SubnetIPv6:        a.subnet6,
		GatewayIPv6:       a.gateway6,
		// The default, 128, refuses what a browser or a package manager opens at once.
		TCPMaxInFlight: 2048,
	}
}

func run(configuration *types.Configuration, settings *proxySettings, frames, worker *os.File) error {
	guest, err := net.FileConn(frames)
	if err != nil {
		return fmt.Errorf("the frame socket: %w", err)
	}
	control, err := net.FileConn(worker)
	if err != nil {
		return fmt.Errorf("the worker's socket: %w", err)
	}
	stream, ok := control.(*net.UnixConn)
	if !ok {
		return fmt.Errorf("the worker's socket is %T", control)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	handover := &handover{worker: stream}
	var options []virtualnetwork.Option
	var proxy *proxy
	if settings != nil {
		names := newNames(nameLimit)
		proxy = newProxy(*settings, names, handover.tell)
		handover.open = proxy.openForWorker(ctx, configuration)
		options = []virtualnetwork.Option{virtualnetwork.WithOutbound(proxy), virtualnetwork.WithDNSHandler(names)}
	}
	network, err := virtualnetwork.New(configuration, options...)
	if err != nil {
		return err
	}
	ended := make(chan error, 2)
	for _, gateway := range []string{configuration.GatewayIP, configuration.GatewayIPv6} {
		listener, err := network.Listen("tcp", net.JoinHostPort(gateway, "0"))
		if err != nil {
			return fmt.Errorf("listening on %s: %w", gateway, err)
		}
		if err := handover.announce(listener.Addr()); err != nil {
			return err
		}
		go handover.serve(listener)
	}
	if proxy != nil {
		go proxy.watch(ctx)
	}
	go func() { ended <- network.AcceptVfkit(ctx, namedConn{guest}) }()
	go func() {
		handover.follow()
		ended <- nil
	}()
	return <-ended
}

// The library prints both addresses, which a socket pair's ends don't have.
type namedConn struct{ net.Conn }

func (namedConn) LocalAddr() net.Addr  { return &net.UnixAddr{Name: "network", Net: "unixgram"} }
func (namedConn) RemoteAddr() net.Addr { return &net.UnixAddr{Name: "guest", Net: "unixgram"} }
