import OSMatesFakeMac
import OSMatesRemoteProtocol

// What can be wrong inside a machine, for looking at it.
extension DemoMac {
    public func stopAgent(of machineID: String) {
        mac.api.set(guestProblem: ProblemError(409, .guestUnavailable, "OSMates Agent doesn’t answer."), of: machineID)
    }

    public func signOut(of machineID: String) {
        mac.api.set(guestProblem: ProblemError(409, .guestNotSignedIn, "Nobody is signed in."), of: machineID)
    }

    // Its SSH server ends every connection.
    public func breakShell(of machineID: String) {
        mac.api.terminals.set(FakeShell(userName: "osmates", hostKeys: []) { _, _ in }, for: machineID)
    }
}
