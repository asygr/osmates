package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
	"net"
	"net/netip"
	"os"
	"sync"
	"syscall"
)

// To the worker, 20 bytes each.
const (
	listening byte = iota
	accepted
	// What the proxy does, in the second byte.
	proxied
	// The program holds the oldest socket the worker sent with `dial`.
	held
)

// From the worker: one byte, and for `dial` the rest of a message with the address the socket it comes with is for.
const (
	confirmed byte = iota
	dial
)

// Hands the worker each connection that reached a listener in the virtual network, as one end of a socket pair, and
// takes the worker's own for hosts the proxy reaches.
type handover struct {
	worker *net.UnixConn
	lock   sync.Mutex
	// The handed over ends the worker has not confirmed, oldest first. macOS can shut down a socket whose only reference
	// is a message on its way, so each stays open here until then.
	unconfirmed []int
	// Nil without a proxy.
	open func(address netip.AddrPort, worker net.Conn)
}

// 20 bytes: the kind, 4 or 6, the port in network order, and the address, whose IPv4 form takes the first 4 of 16.
func message(kind byte, address net.Addr) ([]byte, error) {
	if address == nil {
		return append([]byte{kind}, make([]byte, 19)...), nil
	}
	tcp, ok := address.(*net.TCPAddr)
	if !ok {
		return nil, fmt.Errorf("a TCP address, not %T", address)
	}
	bytes := make([]byte, 20)
	bytes[0], bytes[1] = kind, 6
	binary.BigEndian.PutUint16(bytes[2:], uint16(tcp.Port))
	if ip := tcp.IP.To4(); ip != nil {
		bytes[1] = 4
		copy(bytes[4:], ip)
	} else {
		copy(bytes[4:], tcp.IP.To16())
	}
	return bytes, nil
}

// Takes the descriptors, also when it fails.
func (h *handover) send(kind byte, address net.Addr, descriptors ...int) error {
	bytes, err := message(kind, address)
	h.lock.Lock()
	defer h.lock.Unlock()
	h.unconfirmed = append(h.unconfirmed, descriptors...)
	if err == nil {
		var rights []byte
		if len(descriptors) > 0 {
			rights = syscall.UnixRights(descriptors...)
		}
		var written int
		written, _, err = h.worker.WriteMsgUnix(bytes, rights, nil)
		if err == nil && written != len(bytes) {
			_, err = h.worker.Write(bytes[written:])
		}
	}
	if err != nil {
		h.unconfirmed = h.unconfirmed[:len(h.unconfirmed)-len(descriptors)]
		for _, descriptor := range descriptors {
			_ = syscall.Close(descriptor)
		}
	}
	return err
}

// Until the worker's socket ends, or sends what no worker does.
func (h *handover) follow() {
	defer h.release(math.MaxInt)
	for {
		kind, socket, err := h.receive()
		if err != nil {
			return
		}
		switch {
		case kind == confirmed && socket == nil:
			h.release(1)
		case kind == dial && socket != nil:
			rest := make([]byte, 19)
			if _, err := io.ReadFull(h.worker, rest); err != nil {
				_ = socket.Close()
				return
			}
			if h.send(held, nil) != nil {
				_ = socket.Close()
				return
			}
			h.opened(rest, socket)
		default:
			if socket != nil {
				_ = socket.Close()
			}
			return
		}
	}
}

func (h *handover) release(count int) {
	h.lock.Lock()
	defer h.lock.Unlock()
	count = min(count, len(h.unconfirmed))
	for _, descriptor := range h.unconfirmed[:count] {
		_ = syscall.Close(descriptor)
	}
	h.unconfirmed = h.unconfirmed[count:]
}

// A message's first byte, and the socket that came with it.
func (h *handover) receive() (byte, *os.File, error) {
	first, rights := make([]byte, 1), make([]byte, syscall.CmsgSpace(4))
	count, length, _, _, err := h.worker.ReadMsgUnix(first, rights)
	if err != nil {
		return 0, nil, err
	}
	if count == 0 {
		return 0, nil, io.EOF
	}
	if length == 0 {
		return first[0], nil, nil
	}
	messages, err := syscall.ParseSocketControlMessage(rights[:length])
	if err != nil || len(messages) != 1 {
		return 0, nil, errors.New("the worker's message can't be read")
	}
	descriptors, err := syscall.ParseUnixRights(&messages[0])
	if err != nil || len(descriptors) != 1 {
		return 0, nil, errors.New("the worker's message can't be read")
	}
	syscall.CloseOnExec(descriptors[0])
	return first[0], os.NewFile(uintptr(descriptors[0]), "dialed"), nil
}

// The address is as `message` writes it, without the kind.
func (h *handover) opened(address []byte, socket *os.File) {
	worker, err := net.FileConn(socket)
	_ = socket.Close()
	if err != nil {
		return
	}
	ip := address[3:]
	if address[0] == 4 {
		ip = ip[:4]
	}
	host, _ := netip.AddrFromSlice(ip)
	if h.open == nil {
		_ = worker.Close()
		return
	}
	go h.open(netip.AddrPortFrom(host, binary.BigEndian.Uint16(address[1:])), worker)
}

func (h *handover) announce(address net.Addr) error {
	return h.send(listening, address)
}

func (h *handover) tell(state proxyState) {
	bytes, _ := message(proxied, nil)
	bytes[1] = byte(state)
	h.lock.Lock()
	defer h.lock.Unlock()
	_, _ = h.worker.Write(bytes)
}

func (h *handover) serve(listener net.Listener) {
	for {
		guest, err := listener.Accept()
		if err != nil {
			return
		}
		if err := h.hand(guest); err != nil {
			_ = guest.Close()
		}
	}
}

func (h *handover) hand(guest net.Conn) error {
	syscall.ForkLock.RLock()
	pair, err := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if err != nil {
		syscall.ForkLock.RUnlock()
		return err
	}
	syscall.CloseOnExec(pair[0])
	syscall.CloseOnExec(pair[1])
	syscall.ForkLock.RUnlock()
	file := os.NewFile(uintptr(pair[0]), "diverted")
	defer file.Close()
	local, err := net.FileConn(file)
	if err != nil {
		_ = syscall.Close(pair[1])
		return err
	}
	if err := h.send(accepted, guest.RemoteAddr(), pair[1]); err != nil {
		_ = local.Close()
		return err
	}
	go splice(guest, local)
	return nil
}

func splice(guest, worker net.Conn) {
	var ways sync.WaitGroup
	for _, way := range [][2]net.Conn{{guest, worker}, {worker, guest}} {
		ways.Add(1)
		go func(target, source net.Conn) {
			defer ways.Done()
			_, err := io.Copy(target, source)
			if half, ok := target.(interface{ CloseWrite() error }); ok && err == nil {
				_ = half.CloseWrite()
				return
			}
			_ = guest.Close()
			_ = worker.Close()
		}(way[0], way[1])
	}
	ways.Wait()
	_ = guest.Close()
	_ = worker.Close()
}
