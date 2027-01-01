---
status: accepted
date: 2027-01-01
---

# ADR-0301: A proxy per machine on the VPN Compatible network

## Context

People want one machine's traffic to leave through a proxy, and nothing of it past the proxy
([discussion 744](https://github.com/osmates/osmates/discussions/744)). Settings inside the guest don't give that: each
program reads them or not, and the guest can change them. On the VPN Compatible network
([ADR-0300](0300-vpn-compatible-network.md)) `osmates-net` already ends each of the guest's connections and opens it
again, so the one place that opens them can open them through a proxy.

Two things would go around it: names, which the gateway's DNS asks the Mac's resolver, and the connections OSMates
opens for the guest elsewhere, in the worker's relays ([ADR-0086](0086-worker-enforces-network-egress-policy.md)) and in
the credential proxy ([ADR-0160](0160-proxy-credentials.md)).

## Decision

1. A machine on VPN Compatible has at most one proxy: SOCKS5 (RFC 1928, with RFC 1929's username and password) or HTTP
   CONNECT (RFC 9110, with Basic authentication). Other network kinds have none, and choosing one drops the proxy and
   its password.
2. Every connection of the guest goes through the proxy or fails. There is no fallback, no list of exceptions and no
   setting for either. `osmates-net` gives gVisor's forwarders a dialer that knows only the proxy, and the one host it
   connects to itself is the proxy's.
3. The guest's names go to the proxy as names. `osmates-net` answers each A query with an address of its own from
   198.18.0.0/15, the range RFC 2544 set aside for tests, which the internet doesn't route, and sends the name to the
   proxy when the guest connects to that address. Other record types get no data. The Mac's resolver is asked for one
   name alone, the proxy's own. An IPv6 address the guest already has goes to the proxy as one.
4. UDP passes once a SOCKS5 proxy took a UDP ASSOCIATE. Until then, and with HTTP always, the guest gets ICMP port
   unreachable, so a browser leaves HTTP/3 at once. Ping gets no answer.
5. The egress filter stays in front, unchanged in what it decides. Its lookups and its relays' connections go to
   `osmates-net` by a message on the handover stream, with one end of a socket pair, so the worker holds neither a way
   past the proxy nor the password. A name rule keeps the addresses of point 3 as it keeps public ones.
6. The credential proxy in `osmatesd` reaches a service through the same proxy, with Network.framework's
   `ProxyConfiguration`, its failover off, and the service's name rather than an address. It refuses a proxied machine
   it has no proxy for.
7. A Linux guest's DNS through its agent ([ADR-0015](0015-linux-machines-from-cloud-images.md)) is off for a proxied
   machine, and its seed names none of the Mac's name servers.
8. SOCKS5's messages are `statute`'s, of go-socks5 (MIT), and CONNECT is `net/http`'s. OSMates' fork of
   gvisor-tap-vsock takes the dialer and the DNS handler as options of `virtualnetwork.New`.
9. The password is a Keychain item of `osmatesd`'s, `<machine>.proxy-password`. `osmatesd` hands it to `osmates-net` on
   a descriptor, not in its arguments or environment. `config.json` has the kind, host, port and username. The audit
   trail and diagnostics have neither the password nor the username. A change that keeps the username may leave the
   password out. A machine whose item is gone doesn't get a network, and says to enter it again.
10. The proxy changes while the machine is shut down, as the network's kind does. The person changes it in Machine
    Settings > Network, or with `vm create` and `vm set`, which read the password from standard input. An agent reads
    the kind, host and port, and can't set, change or remove it, nor choose another network.
11. `osmates-net` checks the proxy at the start and, while something is wrong, every 5 seconds. What it finds is the
    machine's network status: the proxy doesn't answer, isn't of its kind, or refused the sign-in. The guest agent's own
    checks of the internet are off, as they would go out through the proxy.
12. A clone on this Mac keeps the proxy and its password. Exports, templates and roaming don't carry a network, so they
    carry no proxy, and the machine arrives on NAT.

## Consequences

- A proxy that is down leaves the machine without a network, and `vm info`, the window and MCP say which proxy.
- Every name resolves, as only the proxy knows which exist. A name that doesn't fails when the guest connects. Programs
  that need other records, such as MX or SRV, get none.
- The proxy chooses the address of a name, so the filter can't tell a name it allowed that leads to a private address or
  to the proxy's own loopback. That network is the proxy's to keep. With a proxy on the Mac, that is the Mac's loopback,
  so `vm info` and the Network pane don't say what the machine reaches of the Mac.
- Under a name rule, a TLS connection to an address the guest didn't get from DNS is refused.
- The egress log has the names, with the 198.18.0.0/15 addresses beside them.
- An HTTP proxy shows a refused sign-in only once the guest connects somewhere, as a check has no host to ask for.
- Basic authentication and RFC 1929 send the password in the clear to the proxy, as their standards do.
- `osmates-net` holds the password, in App Sandbox, with the guest's packets. A guest that takes it over has the
  password and the Mac's network without the proxy.
- The Keychain has one more item per machine with a sign-in, which goes with the proxy, the network kind or the machine.

## Alternatives

- DNS over TCP through the proxy to a resolver: OSMates would choose the resolver, many HTTP proxies allow CONNECT to
  port 443 only, and names only the proxy's network knows, and its rules by name, would fail.
- `golang.org/x/net/proxy`: no UDP ASSOCIATE, and a refused sign-in is only text in an error.
- Resolving on the Mac and sending the proxy addresses: the names leak, which is what the proxy is for.
- A proxy on NAT and shared networks: vmnet forwards those packets in the kernel, where no program of OSMates' can send
  them elsewhere.
- Proxy settings in the guest: programs that don't read them go out directly.
- Changing it while the machine runs: connections already open would stay on the old way.
- A managed preference: none sets a machine's network kind, and this is part of it.
