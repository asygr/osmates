# go-socks5

`github.com/things-go/go-socks5` v0.1.5, a Go module that osmates-net links, the network helper of VPN Compatible
machines. Its `statute` package reads and writes the SOCKS5 messages of a machine's proxy
([ADR-0301](../../docs/adr/0301-proxy-per-machine.md)). Its server is in the tests only. `osmates-net/go.mod` pins it and
`go.sum` has its digest.

## Updating

1. In `osmates-net`, run `go get github.com/things-go/go-socks5@<version>` and `go mod tidy`.
2. Set the version and the license's digest in `component.json`.
3. Run `make test-network-helper`.
