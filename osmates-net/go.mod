module github.com/osmates/osmates/osmates-net

go 1.26.7

toolchain go1.27.5

replace github.com/containers/gvisor-tap-vsock => github.com/osmates/gvisor-tap-vsock v0.9.2-0.20270101115136-249088d63e53

require (
	github.com/containers/gvisor-tap-vsock v0.0.0-00010101000000-000000000000
	github.com/miekg/dns v1.1.74
	github.com/sirupsen/logrus v1.10.2
	github.com/things-go/go-socks5 v0.1.5
	gvisor.dev/gvisor v0.0.0-20261008000517-3b87f090dbda
)

require (
	github.com/Microsoft/go-winio v0.6.4 // indirect
	github.com/google/btree v1.1.2 // indirect
	github.com/google/gopacket v1.1.19 // indirect
	github.com/inetaf/tcpproxy v0.0.0-20260515195445-c159a6051109 // indirect
	github.com/insomniacslk/dhcp v0.0.0-20261014062924-c6bb46ad3f3a // indirect
	github.com/mdlayher/socket v0.8.0 // indirect
	github.com/mdlayher/vsock v1.4.0 // indirect
	github.com/pierrec/lz4/v4 v4.1.14 // indirect
	github.com/u-root/uio v0.0.0-20240224005618-d2acac8f3701 // indirect
	golang.org/x/crypto v0.61.0 // indirect
	golang.org/x/exp v0.0.0-20250711185948-6ae5c78190dc // indirect
	golang.org/x/net v0.65.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/sys v0.51.0 // indirect
	golang.org/x/time v0.15.0 // indirect
)
