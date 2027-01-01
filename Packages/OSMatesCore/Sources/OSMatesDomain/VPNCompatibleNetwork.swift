// The addresses of a VPN Compatible machine's network, which it alone is on: its gateway is a TCP/IP stack in a program
// of its own, not an interface of the Mac's, so every such machine has the same ones (ADR-0300).
public enum VPNCompatibleNetwork {
    public static let subnet = "192.168.127.0/24"
    public static let gateway = "192.168.127.1"
    public static let guest = "192.168.127.2"
    // A Unique Local Address prefix (RFC 4193) whose global identifier spells "osmates".
    public static let ipv6Prefix = "fd6f:736d:6174:6573::/64"
    public static let ipv6Gateway = "fd6f:736d:6174:6573::1"
    public static let gatewayMACAddress = "5a:94:ef:e4:0c:dd"
    public static let maximumFrameSize = 1514
    // Behind a proxy a name has an address of its own here, which stands for it in the guest (ADR-0301).
    public static let proxiedNames = "198.18.0.0/15"
}
