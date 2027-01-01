# gvisor-tap-vsock

`pkg/virtualnetwork` is the network of a VPN Compatible machine
([ADR-0300](../../docs/adr/0300-vpn-compatible-network.md)): a TCP/IP stack with DHCP and DNS that opens the guest's
connections again with the Mac's sockets. `osmates-net` links it.

## The fork

[osmates/gvisor-tap-vsock](https://github.com/osmates/gvisor-tap-vsock), branch `osmates`, is upstream's `main` with:

- IPv6 in the guest's network, the commits of upstream's pull request 745.
- `Listen` on an IPv6 address.
- A connection to the stack's own address with no listener there is refused, where upstream connects to that address
  from the Mac.
- Options of `New`: an outbound dialer in place of the Mac's sockets and a DNS handler in place of the Mac's resolver,
  which a machine with a proxy has ([ADR-0301](../../docs/adr/0301-proxy-per-machine.md)).

## Updating

1. Rebase `osmates` on upstream's `main` as [the fork rules](../README.md) say, and push it.
2. In `osmates-net`, run `go mod edit -replace github.com/containers/gvisor-tap-vsock=github.com/osmates/gvisor-tap-vsock@<commit>`
   and `go mod tidy`.
3. Set the commits and the archive's SHA-256 in `component.json`, and the versions, notices and digests of the modules
   `go list -deps` names.
4. Run `make network-helper test-network-helper`, then the machine checks of ADR-0300.
