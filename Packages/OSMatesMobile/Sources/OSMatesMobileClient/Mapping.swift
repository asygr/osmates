import CryptoKit
import Foundation
import OSMatesMobileDomain
import OSMatesRemoteAPI
import OSMatesRemoteProtocol

typealias Schemas = Components.Schemas

extension MacAddress {
    init(_ address: Schemas.Address) {
        self.init(host: address.host, port: address.port, kind: Kind(rawValue: address.kind.text) ?? .unknown)
    }
}

extension MacDetails {
    init(_ mac: Schemas.Mac) {
        self.init(
            name: mac.name, model: mac.model, macOSVersion: mac.macOSVersion, appVersion: mac.appVersion,
            addresses: mac.addresses.map(MacAddress.init),
            capabilities: Set(mac.capabilities.compactMap(MacCapability.init)))
    }
}

extension MachineState {
    init(_ state: Schemas.MachineState) {
        self =
            switch state.known {
            case .starting: .starting
            case .waitingToStart: .waitingToStart
            case .running: .running
            case .paused: .paused
            case .stopping: .stopping
            case .off: .off
            case .failed: .failed
            case .suspended: .suspended
            case .offline: .offline
            case nil: .other(state.text)
            }
    }
}

extension GuestSystem {
    init(_ system: Schemas.System?) {
        self =
            switch system?.known {
            case .linux: .linux
            case .macOS: .macOS
            case .windows: .windows
            case .freeBSD: .freeBSD
            case .android: .android
            case nil: .other
            }
    }
}

extension StateDetail {
    init(_ detail: Schemas.StateDetail) {
        self =
            switch detail.kind.known {
            case .installingUpdates: .installingUpdates(percent: detail.percent)
            case .waitingForMachines: .waitingForMachines(detail.waitsFor ?? [])
            case nil: .other(detail.title)
            }
    }
}

extension MachineWhereabouts {
    init(_ place: Schemas.Place) {
        self =
            switch place.kind.known {
            case .thisMac: .thisMac
            case .otherMac: .otherMac(place.macName)
            case .moved: .moved(to: place.macName)
            case .parked: .parked
            case .leaving: .leaving
            case .arriving: .arriving
            case .preparing: .preparing
            case .missing: .missing(store: place.storeName)
            case nil: .other(place.title)
            }
    }
}

extension MachineSummary {
    init(_ machine: Schemas.MachineSummary) {
        self.init(
            id: machine.id, name: machine.name, state: MachineState(machine.state),
            stateDetail: machine.stateDetail.map(StateDetail.init),
            problem: machine.stateProblem.map(MacProblem.init), system: GuestSystem(machine.system),
            systemTitle: machine.systemTitle, cpuCount: machine.cpuCount, memoryBytes: machine.memoryBytes,
            diskBytes: machine.diskBytes, isTemplate: machine.isTemplate,
            isTemporary: machine.isTemporary == true,
            agent: machine.agent.map { AgentHold(name: $0.name, isPaused: $0.isPaused) },
            place: machine.place.map(MachineWhereabouts.init),
            actions: machine.actions.map(MachineAction.init))
    }
}

extension MachineDetails {
    init(_ machine: Schemas.Machine) {
        let (guest, hardware) = (machine.guest, machine.hardware)
        self.init(
            summary: MachineSummary(machine.summary),
            displays: machine.displays.map { Display(width: $0.width, height: $0.height) },
            keyCombinations: machine.keyCombinations.map { combination in
                KeyCombination(title: combination.title, usages: combination.usages.map { UInt16(clamping: $0) })
            },
            guestAgent: GuestAgent(guest.agentState), userName: guest.userName, guestVersion: guest.version,
            sharedFolders: hardware.sharedFolders.map { SharedFolder(name: $0.name, isReadOnly: $0.isReadOnly) },
            usbDevices: hardware.usbDevices.map(\.name), hasCamera: hardware.camera,
            hasMicrophone: hardware.microphone, hasSecureBoot: hardware.secureBoot,
            hasTPM: hardware.tpm, hasNestedVirtualization: hardware.nestedVirtualization,
            snapshotCount: machine.snapshotCount, forceStopWarning: machine.forceStopWarning.map(ForceStopWarning.init))
    }
}

extension MachineDetails.GuestAgent {
    init(_ state: Schemas.Guest.AgentStatePayload) {
        self =
            switch state.known {
            case .missing: .missing
            case .starting: .starting
            case .running: .running
            case .outdated: .outdated
            case nil: .other(state.text)
            }
    }
}

extension ForceStopWarning {
    init(_ warning: Schemas.Machine.ForceStopWarningPayload) {
        self =
            switch warning.known {
            case .breaksShutdown: .breaksShutdown
            case .breaksUpdate: .breaksUpdate
            case .losesUnsavedWork, nil: .losesUnsavedWork
            }
    }
}

extension PairedMac {
    // Nil for a Mac whose keys aren't on the curve.
    public init?(_ mac: Components.Schemas.PairedMac, deviceID: String, pin: KeyPin, addresses: [MacAddress]) {
        guard let signing = mac.signingKey.signingKey, let sealing = mac.sealingKey.agreementKey,
            signing.thumbprint == mac.id
        else { return nil }
        self.init(
            id: mac.id, deviceID: deviceID, name: mac.name, pin: pin, signingKey: signing.x963Representation,
            sealingKey: sealing.x963Representation, addresses: addresses)
    }
}

extension Schemas.DeviceDescription {
    init(_ device: DeviceDescription) {
        let kind: Schemas.DeviceKind.Value1Payload =
            switch device.kind {
            case .iPhone: .iPhone
            case .iPad: .iPad
            case .appleWatch: .appleWatch
            case .mac: .mac
            }
        self.init(name: device.name, kind: .init(kind), model: device.model)
    }
}
