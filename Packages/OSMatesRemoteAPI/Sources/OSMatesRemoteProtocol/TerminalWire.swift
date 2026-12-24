// A terminal's socket: the bytes of one SSH connection to the machine's port 22, in binary messages cut anywhere
// (docs/remote-protocol.md section 5.2).
public enum TerminalWire {
    public static let subprotocol = "v1.ssh.osmates.com"
}
