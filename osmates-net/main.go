// osmates-net is a machine's VPN Compatible network: it ends the guest's connections in a TCP/IP stack of its own and
// opens them again with the Mac's sockets, so they take the route every Mac app's take.
//
// Standard input is the datagram socket the guest's Ethernet frames cross. Descriptor 3 is a stream to the worker, for
// the connections its filter diverted, which the worker confirms with a byte each. The program ends when either one does.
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
	flag.Parse()
	// The library logs what a guest sends it.
	logrus.SetOutput(io.Discard)
	if err := run(addresses.configuration(), os.Stdin, os.NewFile(3, "worker")); err != nil {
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

func run(configuration *types.Configuration, frames, worker *os.File) error {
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
	network, err := virtualnetwork.New(configuration)
	if err != nil {
		return err
	}
	ended := make(chan error, 2)
	handover := &handover{worker: stream}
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
	go func() { ended <- network.AcceptVfkit(context.Background(), namedConn{guest}) }()
	go func() {
		handover.confirm()
		ended <- nil
	}()
	return <-ended
}

// The library prints both addresses, which a socket pair's ends don't have.
type namedConn struct{ net.Conn }

func (namedConn) LocalAddr() net.Addr  { return &net.UnixAddr{Name: "network", Net: "unixgram"} }
func (namedConn) RemoteAddr() net.Addr { return &net.UnixAddr{Name: "guest", Net: "unixgram"} }
