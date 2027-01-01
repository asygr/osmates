package main

import (
	"context"
	"encoding/binary"
	"io"
	"net"
	"os"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/sirupsen/logrus"
	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/link/ethernet"
	"gvisor.dev/gvisor/pkg/tcpip/network/arp"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv6"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
)

var testAddresses = addresses{
	subnet: "192.168.127.0/24", gateway: "192.168.127.1", guest: "192.168.127.2",
	subnet6: "fd6f:736d:6174:6573::/64", gateway6: "fd6f:736d:6174:6573::1",
	gatewayMAC: "5a:94:ef:e4:0c:dd", guestMAC: "5a:94:ef:e4:0c:ee",
}

const (
	guest6 = "fd6f:736d:6174:6573::2"
	// Only here does an address reach the Mac's loopback, so a test needs no other network.
	loopback = "192.168.127.254"
)

type running struct {
	guest  *stack.Stack
	worker *net.UnixConn
	frames *os.File
	ports  map[byte]uint16
	ended  chan error
}

func pair(t *testing.T, kind int) (*os.File, *os.File) {
	t.Helper()
	ends, err := syscall.Socketpair(syscall.AF_UNIX, kind, 0)
	if err != nil {
		t.Fatal(err)
	}
	return os.NewFile(uintptr(ends[0]), "ours"), os.NewFile(uintptr(ends[1]), "theirs")
}

func (r *running) receive(t *testing.T) (kind, family byte, address *net.TCPAddr, file *os.File) {
	t.Helper()
	bytes, rights := make([]byte, 20), make([]byte, syscall.CmsgSpace(4))
	_ = r.worker.SetReadDeadline(time.Now().Add(10 * time.Second))
	count, rightsCount, _, _, err := r.worker.ReadMsgUnix(bytes, rights)
	if err != nil || count != len(bytes) {
		t.Fatalf("%d bytes, %v", count, err)
	}
	if rightsCount > 0 {
		messages, err := syscall.ParseSocketControlMessage(rights[:rightsCount])
		if err != nil {
			t.Fatal(err)
		}
		descriptors, err := syscall.ParseUnixRights(&messages[0])
		if err != nil {
			t.Fatal(err)
		}
		file = os.NewFile(uintptr(descriptors[0]), "handed over")
	}
	length := map[byte]int{4: 4, 6: 16}[bytes[1]]
	return bytes[0], bytes[1], &net.TCPAddr{IP: bytes[4 : 4+length], Port: int(binary.BigEndian.Uint16(bytes[2:]))}, file
}

func (r *running) confirm(t *testing.T) {
	t.Helper()
	if _, err := r.worker.Write([]byte{0}); err != nil {
		t.Fatal(err)
	}
}

func TestMain(m *testing.M) {
	logrus.SetOutput(io.Discard)
	os.Exit(m.Run())
}

// The program with a guest's own TCP/IP stack at the other end of its frame socket.
func start(t *testing.T) *running {
	t.Helper()
	return startBehind(t, nil)
}

func startBehind(t *testing.T, settings *proxySettings) *running {
	t.Helper()
	frames, theirFrames := pair(t, syscall.SOCK_DGRAM)
	workerFile, theirWorker := pair(t, syscall.SOCK_STREAM)
	worker, err := net.FileConn(workerFile)
	if err != nil {
		t.Fatal(err)
	}
	_ = workerFile.Close()
	r := &running{worker: worker.(*net.UnixConn), frames: frames, ports: map[byte]uint16{}, ended: make(chan error, 1)}
	configuration := testAddresses.configuration()
	configuration.NAT = map[string]string{loopback: "127.0.0.1"}
	go func() { r.ended <- run(configuration, settings, theirFrames, theirWorker) }()
	for range 2 {
		kind, family, address, _ := r.receive(t)
		if kind != listening {
			t.Fatalf("message %d before both listeners", kind)
		}
		r.ports[family] = uint16(address.Port)
	}
	link := channel.New(512, 1514, tcpip.LinkAddress(mac(t, testAddresses.guestMAC)))
	r.guest = stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{arp.NewProtocol, ipv4.NewProtocol, ipv6.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	if err := r.guest.CreateNIC(1, ethernet.New(link)); err != nil {
		t.Fatal(err)
	}
	r.address(t, ipv4.ProtocolNumber, testAddresses.guest, 24)
	r.address(t, ipv6.ProtocolNumber, guest6, 64)
	r.guest.SetRouteTable([]tcpip.Route{
		{Destination: header.IPv4EmptySubnet, Gateway: address(testAddresses.gateway), NIC: 1},
		{Destination: header.IPv6EmptySubnet, Gateway: address(testAddresses.gateway6), NIC: 1},
	})
	ctx, cancel := context.WithCancel(context.Background())
	conn, err := net.FileConn(frames)
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			packet := link.ReadContext(ctx)
			if packet == nil {
				return
			}
			_, _ = conn.Write(packet.ToView().AsSlice())
			packet.DecRef()
		}
	}()
	go func() {
		bytes := make([]byte, 65536)
		for {
			count, err := conn.Read(bytes)
			if err != nil {
				return
			}
			packet := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(append([]byte(nil), bytes[:count]...))})
			link.InjectInbound(0, packet)
			packet.DecRef()
		}
	}()
	t.Cleanup(func() {
		cancel()
		_ = conn.Close()
		_ = r.worker.Close()
		r.guest.Destroy()
	})
	return r
}

func mac(t *testing.T, text string) net.HardwareAddr {
	t.Helper()
	parsed, err := net.ParseMAC(text)
	if err != nil {
		t.Fatal(err)
	}
	return parsed
}

func address(text string) tcpip.Address {
	ip := net.ParseIP(text)
	if ip4 := ip.To4(); ip4 != nil {
		return tcpip.AddrFrom4Slice(ip4)
	}
	return tcpip.AddrFrom16Slice(ip)
}

func (r *running) address(t *testing.T, protocol tcpip.NetworkProtocolNumber, text string, prefix int) {
	t.Helper()
	if err := r.guest.AddProtocolAddress(1, tcpip.ProtocolAddress{
		Protocol:          protocol,
		AddressWithPrefix: tcpip.AddressWithPrefix{Address: address(text), PrefixLen: prefix},
	}, stack.AddressProperties{}); err != nil {
		t.Fatal(err)
	}
}

func (r *running) dial(t *testing.T, host string, port uint16) (*gonet.TCPConn, error) {
	t.Helper()
	protocol := tcpip.NetworkProtocolNumber(ipv6.ProtocolNumber)
	if net.ParseIP(host).To4() != nil {
		protocol = ipv4.ProtocolNumber
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return gonet.DialContextTCP(ctx, r.guest, tcpip.FullAddress{NIC: 1, Addr: address(host), Port: port}, protocol)
}

func TestHandsAConnectionToTheWorkerWithTheGuestsAddress(t *testing.T) {
	r := start(t)
	for family, gateway := range map[byte]string{4: testAddresses.gateway, 6: testAddresses.gateway6} {
		conn, err := r.dial(t, gateway, r.ports[family])
		if err != nil {
			t.Fatal(err)
		}
		kind, _, from, file := r.receive(t)
		if kind != accepted || from.String() != conn.LocalAddr().String() || file == nil {
			t.Fatalf("message %d from %v with %v, not from %v", kind, from, file, conn.LocalAddr())
		}
		r.confirm(t)
		if _, err := conn.Write([]byte("question")); err != nil {
			t.Fatal(err)
		}
		_ = conn.CloseWrite()
		asked, err := io.ReadAll(file)
		if string(asked) != "question" || err != nil {
			t.Fatalf("%q, %v", asked, err)
		}
		_, _ = file.Write([]byte("answer"))
		_ = file.Close()
		answered, err := io.ReadAll(conn)
		if string(answered) != "answer" || err != nil {
			t.Fatalf("%q, %v", answered, err)
		}
	}
}

// While the program holds the end it handed over, the worker's close doesn't reach the guest.
func TestHoldsAnEndUntilTheWorkerConfirmsIt(t *testing.T) {
	r := start(t)
	conn, err := r.dial(t, testAddresses.gateway, r.ports[4])
	if err != nil {
		t.Fatal(err)
	}
	_, _, _, file := r.receive(t)
	_ = file.Close()
	_ = conn.SetReadDeadline(time.Now().Add(300 * time.Millisecond))
	if _, err := conn.Read(make([]byte, 1)); !os.IsTimeout(err) {
		t.Fatalf("closed before the worker confirmed it: %v", err)
	}
	r.confirm(t)
	_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	if _, err := conn.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("still held after the worker confirmed it: %v", err)
	}
}

func TestOpensTheGuestsConnectionFromTheMac(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err == nil {
			_, _ = io.Copy(conn, conn)
			_ = conn.Close()
		}
	}()
	r := start(t)
	conn, err := r.dial(t, loopback, uint16(listener.Addr().(*net.TCPAddr).Port))
	if err != nil {
		t.Fatal(err)
	}
	sent := make([]byte, 1<<20)
	for index := range sent {
		sent[index] = byte(index * 7)
	}
	go func() {
		_, _ = conn.Write(sent)
		_ = conn.CloseWrite()
	}()
	echoed, err := io.ReadAll(conn)
	if err != nil || string(echoed) != string(sent) {
		t.Fatalf("%d of %d bytes, %v", len(echoed), len(sent), err)
	}
}

func TestRefusesWhatTheMacCantReach(t *testing.T) {
	r := start(t)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := uint16(listener.Addr().(*net.TCPAddr).Port)
	_ = listener.Close()
	conn, err := r.dial(t, loopback, port)
	if err == nil {
		_ = conn.Close()
	}
	if err == nil || !strings.Contains(err.Error(), "refused") {
		t.Fatalf("a closed port gave %v", err)
	}
}

// On the Mac's own network the gateway's address is another machine's, or nobody's and never answered.
func TestRefusesTheGatewaysOtherPorts(t *testing.T) {
	r := start(t)
	for _, gateway := range []string{testAddresses.gateway, testAddresses.gateway6} {
		conn, err := r.dial(t, gateway, 81)
		if err == nil {
			_ = conn.Close()
		}
		if err == nil || !strings.Contains(err.Error(), "refused") {
			t.Fatalf("TCP to %s gave %v", gateway, err)
		}
		protocol := tcpip.NetworkProtocolNumber(ipv6.ProtocolNumber)
		if net.ParseIP(gateway).To4() != nil {
			protocol = ipv4.ProtocolNumber
		}
		datagrams, err := gonet.DialUDP(r.guest, nil, &tcpip.FullAddress{NIC: 1, Addr: address(gateway), Port: 81}, protocol)
		if err != nil {
			t.Fatal(err)
		}
		_, _ = datagrams.Write([]byte("anyone"))
		// An ICMP error doesn't wake a waiting read; the next one returns it.
		for range 50 {
			_ = datagrams.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
			if _, err = datagrams.Read(make([]byte, 16)); err == nil || !os.IsTimeout(err) {
				break
			}
		}
		_ = datagrams.Close()
		if err == nil || !strings.Contains(err.Error(), "refused") {
			t.Fatalf("UDP to %s gave %v", gateway, err)
		}
	}
}

func TestKeepsTheMacsLoopbackOutWithoutNAT(t *testing.T) {
	if nat := testAddresses.configuration().NAT; len(nat) != 0 {
		t.Fatal(nat)
	}
}

func TestEndsWithTheWorkersSocket(t *testing.T) {
	r := start(t)
	_ = r.worker.Close()
	select {
	case <-r.ended:
	case <-time.After(10 * time.Second):
		t.Fatal("still running")
	}
}
