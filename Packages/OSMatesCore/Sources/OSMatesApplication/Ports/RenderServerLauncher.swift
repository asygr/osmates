import Foundation
import OSMatesDomain

// Starts the render server a machine's worker draws its 3D with (ADR-0254), in a container that holds that machine's
// caches alone (ADR-0255).
public protocol RenderServerLauncher: Sendable {
    func launch(for machine: VirtualMachineID) throws -> LaunchedRenderServer
    // Ends the server's processes that still run.
    func end(_ server: HelperProcess)
    // The machine's caches go: a deleted machine's are no one's, and those of a machine that went back to a snapshot
    // are another state's.
    func discardCaches(of machine: VirtualMachineID, deleted: Bool)
}

public struct LaunchedRenderServer: Sendable {
    public var identifier: HelperProcess
    // The worker's end of an AF_UNIX stream socket to the server, which ends once every copy of it is closed.
    public var socket: FileHandle

    public init(identifier: HelperProcess, socket: FileHandle) {
        self.identifier = identifier
        self.socket = socket
    }
}
