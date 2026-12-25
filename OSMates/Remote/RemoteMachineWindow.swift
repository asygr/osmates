import OSMatesDomain
import OSMatesInterface
import OSMatesMacClient
import OSMatesPresentation
import OSMatesScreenViewer
import SwiftUI

extension FocusedValues {
    // The app's Machine menu acts on it while its window is in front.
    @Entry var remoteMachine: RemoteMachineModel?
}

// A machine of another Mac in a window of this Mac, opened from Remote Macs (ADR-0279).
struct RemoteMachineWindow: View {
    static let id = "remote-machine"

    struct Key: Codable, Hashable, Sendable {
        var mac: RemoteDeviceID
        var machine: VirtualMachineID
    }

    let key: Key
    let otherMacs: OtherMacsClient
    @Environment(RemoteMacsModel.self) private var remoteMacs
    @State private var session: RemoteWindowSession?

    var body: some View {
        Group {
            if let session {
                RemoteMachineView(model: session.model, openAgain: { session.model.open() }) {
                    RemoteDisplay(
                        view: session.display,
                        help: RemoteMachineWords.displayHelp(releasesWithChord: session.capture.releasesWithChord),
                        pointer: session.model.pointerLook.map {
                            RemoteDisplay.Pointer(look: $0, scale: session.model.pictureScale)
                        })
                }
            } else {
                ContentUnavailableView {
                    Label(RemoteMachineWords.notListed, systemImage: "questionmark.square.dashed")
                } description: {
                    Text(RemoteMachineWords.notListedDescription)
                }
            }
        }
        .task {
            guard session == nil, let found = found else { return }
            let session = RemoteWindowSession(
                mac: found.mac, machine: found.machine, otherMacs: otherMacs, remoteMacs: remoteMacs)
            self.session = session
            session.model.open()
        }
        .onChange(of: found?.machine) { _, machine in
            if let machine {
                session?.model.update(machine)
            }
        }
        .onDisappear {
            session?.close()
            session = nil
        }
        .focusedSceneValue(\.remoteMachine, session?.model)
    }

    private var found: (mac: RemoteMacsModel.Mac, machine: RemoteMachine)? {
        guard let mac = remoteMacs.macs.first(where: { $0.id == key.mac }),
            let machine = mac.machines.first(where: { $0.id == key.machine })
        else { return nil }
        return (mac, machine)
    }
}

// One window's view and its capture.
@MainActor
final class RemoteWindowSession {
    let display: RemoteDisplayView
    let model: RemoteMachineModel
    let capture: RemoteInputCapture

    init(
        mac: RemoteMacsModel.Mac, machine: RemoteMachine, otherMacs: OtherMacsClient, remoteMacs: RemoteMacsModel
    ) {
        let (macID, machineID) = (mac.id, machine.id)
        let layer = ScreenLayer()
        display = RemoteDisplayView(layer: layer.layer)
        model = RemoteMachineModel(
            machine: machine, on: mac.name,
            connection: RemoteMachineModel.Connection(
                screen: otherMacs.screen(of: machineID, on: macID, in: layer),
                signIn: { locked in try await remoteMacs.signIn(machineID, on: macID, assumingLocked: locked) },
                control: { change in try await remoteMacs.control(change, of: machineID, on: macID) },
                sessionUndo: { try await remoteMacs.sessionUndo(of: machineID, on: macID) },
                undoAgentSession: { undo, confirm in
                    try await remoteMacs.undoAgentSession(of: machineID, on: macID, from: undo, confirming: confirm)
                },
                power: { action in try await remoteMacs.power(action, of: machineID, on: macID) }))
        capture = RemoteInputCapture(view: display, model: model)
        // Another sheet already showing answers no, as in the machine's window.
        model.confirmUndo = { [weak display, weak model] undo in
            guard let model, let window = display?.window, window.attachedSheet == nil else { return false }
            return await Confirmation.ask(
                RemoteMachineWords.undoAgentSession(undo, of: model), style: .withoutDefault, on: window)
        }
    }

    func close() {
        capture.end()
        model.close()
    }
}
