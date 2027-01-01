---
status: accepted
date: 2026-12-30
---

# ADR-0300: A VPN Compatible network, whose connections are the Mac's own

## Context

Some VPN clients let the Mac's programs through and drop what the Mac forwards for others
([#727](https://github.com/osmates/osmates/issues/727)). A machine on NAT is forwarded: vmnet translates its packets in
the kernel. [ADR-0078](0078-network-start-and-readiness.md) makes the network again on the tunnel, which helps where the
client only moves the route, and not where it filters forwarded packets.

A program that ends the guest's connections itself and opens them again with sockets has the network the Mac's
programs have. That takes a TCP/IP stack, and OSMates writes none of its own
([ADR-0086](0086-worker-enforces-network-egress-policy.md), decision 7).

## Decision

1. A machine's network has a fourth kind, `vpn-compatible`, "VPN Compatible" in the Connection menu. It is never the
   default, and OSMates never switches a machine to it. It changes while the machine is shut down, as the others do.
   Every kind of machine and both engines take it.
2. The stack is gVisor's, through `pkg/virtualnetwork` of gvisor-tap-vsock, which also answers DHCP, router
   solicitations and DNS. `osmates-net`, a Go program in this repository, links it. It sets up no port forwards, no
   HTTP service and no way to the Mac's loopback. IPv6 comes from
   [OSMates' fork](../../ThirdParty/gvisor-tap-vsock/README.md).
3. The program runs in a bundle of its own, `NetworkHelper.app`, in App Sandbox with the network client and server
   entitlements, the second for ping. `osmatesd` starts it for the machine's checked-in worker alone, as it starts the
   render server and for the same reason ([ADR-0254](0254-app-sandbox-for-the-render-server.md)), refuses a bundle
   without the entitlements, and ends it once the worker exited.
4. The worker holds two sockets to it: datagrams, each an Ethernet frame, and a stream for point 6. The program ends
   when either closes.
5. Every run on this network goes through the egress filter, an open one too, as the helper would otherwise connect to
   the Mac's own addresses for the guest ([ADR-0153](0153-guest-isolation-from-host-loopback.md)). The filter also keeps
   TCP ports 7331 and 7332 of the Mac closed, since Remote's listeners know a guest by its address and these
   connections have the Mac's. The listeners can't refuse the Mac's own addresses instead: a browser on the Mac opens
   the page on 7332. Another program of the Mac on either port isn't reached. The addresses are the
   same on every machine: 192.168.127.0/24 and fd6f:736d:6174:6573::/64, the guest at .2 and the gateway at .1. Machines
   on it don't reach each other, and the Mac doesn't reach them at an address. Forwarded ports and `osmates ssh` go
   through the guest agent ([ADR-0084](0084-port-forwards-through-the-guest-agent.md)).
6. The filter's diverted flows need a listener on the gateway, which here is the helper's. It passes each connection it
   took to the worker as one end of a socket pair, with the guest's address and port, and the worker's relays use it in
   place of a Network.framework connection. The helper keeps its own copy of that end until the worker confirms it with
   a byte: macOS sometimes shuts down a socket whose only reference is a message on its way. A socket pair carries no
   reset, so the filter sends the guest one.
7. A helper that ends during a run gets a successor: at once when it had run for 30 seconds, and after a longer wait
   each time, up to 15 seconds, when it had not. The successor has the same addresses, so the guest keeps its lease and
   loses only the connections it had open. A change of the Mac's route makes no new network.

## Consequences

- The guest's traffic comes from a program of OSMates, so per-app rules of the VPN client and of macOS apply to
  `NetworkHelper`. A client that allows only named programs needs it named.
- macOS asks for Local Network access when a guest first reaches a device on the Mac's own network, and refuses the
  connection until the person allows it. The internet and what a VPN routes need no permission (TN3179). macOS names the
  app or `osmatesd` in the question, not the helper it started, so those two carry the name and the reason.
- Transfers with the Mac are slower than on NAT. Through the filter and the helper, a Linux guest took 1 GiB from the
  Mac in 3.5 s on Virtualization.framework and 4.9 s on OSMates' engine. On vmnet, without the filter, it was 1.03 s.
- The gateway answers DHCP, DNS and ping, and refuses every other port. Upstream connects to the gateway's address from
  the Mac instead, where it is another machine's or nobody's, so OSMates' fork refuses it.
- TCP, UDP and ping pass. Other protocols don't, and neither does multicast.
- Suspending keeps the guest's memory, not the helper's connections: they end at the resume.
- The build needs Go, and the app carries 11 MB more.
- Checked with Linux guests on both engines and a Windows guest: addresses, DNS, HTTPS, `osmates ssh`, port forwards, an
  open and an allowlist policy, a helper killed during the run, and a suspension. Not checked: macOS guests, the Mac's
  sleep, and Ivanti Secure Access or another client that filters forwarded packets.
- Points 2, 4 and 6 are amended by [ADR-0301](0301-proxy-per-machine.md) on 2027-01-01: a machine may have a proxy, which
  the program then opens every connection through and answers DNS for. The handover stream also carries the proxy's
  state to the worker and the worker's own connections to the program.

## Alternatives

- vmnet with other settings: every mode still forwards.
- Bridged networking: the machine is a device of its own on the LAN, outside the VPN.
- `gvproxy`, gvisor-tap-vsock's own program: it serves port forwards over HTTP and reaches the Mac's loopback.
- libslirp and passt: the first has no IPv6 router of this kind in a maintained macOS build, the second is Linux's.
- Switching a machine on its own when NAT stops working: the guest's address and what reaches it would change unasked.
