package main

import (
	"container/list"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"

	"github.com/miekg/dns"
)

const (
	nameLimit = 65536
	nameTTL   = 1
)

// RFC 2544's range for benchmarks, which no host on the internet has.
var nameRange = netip.MustParsePrefix("198.18.0.0/15")

var errUnknownName = errors.New("no name has this address")

// The addresses the guest's DNS gives names on a network with a proxy. The proxy gets the name and resolves it, so no
// resolver of the Mac's is asked. An address follows from its name, so a successor of this program gives it again.
type names struct {
	lock      sync.Mutex
	limit     int
	byName    map[string]*list.Element
	byAddress map[netip.Addr]*list.Element
	// The least recently used last.
	used *list.List
}

type named struct {
	name    string
	address netip.Addr
}

func newNames(limit int) *names {
	return &names{
		limit: limit, byName: map[string]*list.Element{}, byAddress: map[netip.Addr]*list.Element{}, used: list.New(),
	}
}

func (n *names) address(of string) netip.Addr {
	n.lock.Lock()
	defer n.lock.Unlock()
	if known, ok := n.byName[of]; ok {
		n.used.MoveToFront(known)
		return known.Value.(named).address
	}
	if n.used.Len() >= n.limit {
		oldest := n.used.Remove(n.used.Back()).(named)
		delete(n.byName, oldest.name)
		delete(n.byAddress, oldest.address)
	}
	count := uint32(1) << (32 - nameRange.Bits())
	base := binary.BigEndian.Uint32(nameRange.Addr().AsSlice())
	digest := sha256.Sum256([]byte(of))
	offset := binary.BigEndian.Uint32(digest[:]) % count
	for {
		var bytes [4]byte
		binary.BigEndian.PutUint32(bytes[:], base+offset)
		address := netip.AddrFrom4(bytes)
		// Not the range's own address nor its broadcast.
		if _, taken := n.byAddress[address]; !taken && offset != 0 && offset != count-1 {
			element := n.used.PushFront(named{name: of, address: address})
			n.byName[of], n.byAddress[address] = element, element
			return address
		}
		offset = (offset + 1) % count
	}
}

// The host a connection to `address` is for, as the proxy is told it. An address of the range that no name has goes
// nowhere.
func (n *names) host(address netip.Addr) (string, error) {
	if !nameRange.Contains(address) {
		return address.String(), nil
	}
	n.lock.Lock()
	defer n.lock.Unlock()
	known, ok := n.byAddress[address]
	if !ok {
		return "", errUnknownName
	}
	n.used.MoveToFront(known)
	return known.Value.(named).name, nil
}

func (n *names) target(address string) (string, error) {
	parsed, err := netip.ParseAddrPort(address)
	if err != nil {
		return "", err
	}
	host, err := n.host(parsed.Addr().Unmap())
	if err != nil {
		return "", err
	}
	return net.JoinHostPort(host, strconv.Itoa(int(parsed.Port()))), nil
}

// Without its final dot and in lower case; false for what must not reach a proxy as a name: one the proxy would read
// as an address (the URL standard's "ends in a number") or as itself, and one with bytes no host name has.
func proxiedName(question string) (string, bool) {
	name := strings.ToLower(strings.TrimSuffix(question, "."))
	if name == "" || len(name) > 253 {
		return "", false
	}
	labels := strings.Split(name, ".")
	for _, label := range labels {
		if label == "" {
			return "", false
		}
		for _, character := range label {
			if (character < 'a' || character > 'z') && (character < '0' || character > '9') &&
				character != '-' && character != '_' {
				return "", false
			}
		}
	}
	last := labels[len(labels)-1]
	if last == "localhost" || endsInNumber(last) {
		return "", false
	}
	return name, true
}

func endsInNumber(label string) bool {
	digits, hexadecimal := strings.CutPrefix(label, "0x")
	for _, character := range digits {
		isDigit := character >= '0' && character <= '9'
		if !isDigit && (!hexadecimal || character < 'a' || character > 'f') {
			return false
		}
	}
	return true
}

func (n *names) answer(query *dns.Msg) *dns.Msg {
	answer := new(dns.Msg).SetReply(query)
	answer.RecursionAvailable = true
	if options := query.IsEdns0(); options != nil {
		answer.SetEdns0(dns.DefaultMsgSize, false)
	}
	if query.Opcode != dns.OpcodeQuery {
		answer.Rcode = dns.RcodeNotImplemented
		return answer
	}
	if len(query.Question) != 1 {
		answer.Rcode = dns.RcodeFormatError
		return answer
	}
	question := query.Question[0]
	if question.Qclass != dns.ClassINET {
		answer.Rcode = dns.RcodeRefused
		return answer
	}
	if question.Name == "." {
		return answer
	}
	name, ok := proxiedName(question.Name)
	if !ok {
		answer.Rcode = dns.RcodeNameError
		return answer
	}
	// Without AAAA the guest takes IPv4, and the proxy picks the family it reaches the name over.
	if question.Qtype == dns.TypeA {
		address := n.address(name)
		answer.Answer = []dns.RR{&dns.A{
			Hdr: dns.RR_Header{Name: question.Name, Rrtype: dns.TypeA, Class: dns.ClassINET, Ttl: nameTTL},
			A:   address.AsSlice(),
		}}
	}
	return answer
}

func (n *names) ServeDNS(writer dns.ResponseWriter, query *dns.Msg) {
	_ = writer.WriteMsg(n.answer(query))
}

// DNS over TCP (RFC 7766) until the other end closes or sends what is no message.
func (n *names) serve(stream net.Conn) {
	defer stream.Close()
	messages := dns.Conn{Conn: stream}
	for {
		query, err := messages.ReadMsg()
		if err != nil || query.Response {
			return
		}
		if messages.WriteMsg(n.answer(query)) != nil {
			return
		}
	}
}
