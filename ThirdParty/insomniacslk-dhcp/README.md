# dhcp

`github.com/insomniacslk/dhcp` v0.0.0-20261014062924-c6bb46ad3f3a, a Go module that osmates-net links, the network helper of VPN Compatible machines
([ADR-0300](../../docs/adr/0300-vpn-compatible-network.md)). `osmates-net/go.mod` pins it and `go.sum` has its digest.

## Updating

Run `go get github.com/insomniacslk/dhcp@latest` and `go mod tidy` in `osmates-net`, set the version here and in
`component.json`, and compare `LICENSE`. Then run `make network-helper test-network-helper` and start a machine on
VPN Compatible: it gets its address from this module.
