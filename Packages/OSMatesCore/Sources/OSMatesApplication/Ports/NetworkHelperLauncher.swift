import Foundation
import OSMatesDomain

// Starts the program that carries a VPN Compatible machine's network, for its worker (ADR-0300).
public protocol NetworkHelperLauncher: Sendable {
    func launch(guest: MACAddress) throws -> LaunchedNetworkHelper
    // Ends the program if it still runs.
    func end(_ helper: HelperProcess)
}

public struct LaunchedNetworkHelper: Sendable {
    public var process: HelperProcess
    // The worker's end of a datagram socket pair, an Ethernet frame a datagram.
    public var frames: FileHandle
    // The worker's end of a stream socket pair, on which the program names its listeners and hands over the connections
    // the filter sent them; the program ends with it.
    public var handover: FileHandle

    public init(process: HelperProcess, frames: FileHandle, handover: FileHandle) {
        self.process = process
        self.frames = frames
        self.handover = handover
    }
}
