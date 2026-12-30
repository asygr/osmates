package main

import (
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"sync"
	"syscall"
)

const (
	listening byte = iota
	accepted
)

// Hands the worker each connection that reached a listener in the virtual network, as one end of a socket pair.
type handover struct {
	worker *net.UnixConn
	lock   sync.Mutex
	// The handed over ends the worker has not confirmed, oldest first. macOS can shut down a socket whose only reference
	// is a message on its way, so each stays open here until then.
	unconfirmed []int
}

// 20 bytes: the kind, 4 or 6, the port in network order, and the address, whose IPv4 form takes the first 4 of 16.
func message(kind byte, address net.Addr) ([]byte, error) {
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
	h.lock.Lock()
	defer h.lock.Unlock()
	h.unconfirmed = append(h.unconfirmed, descriptors...)
	bytes, err := message(kind, address)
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

// Until the worker's socket ends: one byte for each connection the worker holds.
func (h *handover) confirm() {
	bytes := make([]byte, 64)
	for {
		count, err := h.worker.Read(bytes)
		h.lock.Lock()
		if err != nil {
			count = len(h.unconfirmed)
		}
		count = min(count, len(h.unconfirmed))
		for _, descriptor := range h.unconfirmed[:count] {
			_ = syscall.Close(descriptor)
		}
		h.unconfirmed = h.unconfirmed[count:]
		h.lock.Unlock()
		if err != nil {
			return
		}
	}
}

func (h *handover) announce(address net.Addr) error {
	return h.send(listening, address)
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
