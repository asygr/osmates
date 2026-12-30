import Foundation
import OSMatesDomain

extension DeviceMachines {
    func settings(of machine: FoundMachine) async throws -> ServedSettings {
        guard let configuration = machine.listed.configuration else {
            throw ServedProblem(
                .noSuchMachine, "“\(machine.name)” runs from a file of its own, which has its settings.",
                machine: machine.id)
        }
        let rename = ServedEditing(.anyTime, machine.problem(of: .rename))
        guard !configuration.isTemplate else {
            return ServedSettings(name: .init(configuration.name, rename))
        }
        let limits = try await service.resourceLimits(of: machine.reference)
        let networks = try await service.library(includingSpace: false).networks
        let off = ServedEditing(.whileOff, needsOff(machine))
        let live = ServedEditing(.anyTime, machine.problem(of: .changeSettings))
        let disk = configuration.diskSize
        var settings = ServedSettings(
            name: .init(configuration.name, rename),
            cpuCount: .init(
                UInt64(configuration.cpuCount), .cpus(limits, usual: UInt64(configuration.cpuCount)), off),
            memorySize: .init(configuration.memorySize, .memory(limits, usual: configuration.memorySize), off),
            diskSize: .init(
                disk,
                ServedRange(
                    minimum: disk, maximum: MachineConfiguration.maximumDiskSize, step: DiskGrowth.unit, usual: disk),
                off))
        if !configuration.isEphemeral {
            settings.startsAtLogin = .init(configuration.startsAtLogin == true, live)
        }
        if configuration.offersDisplayCount(on: limits.macOS) {
            settings.displayCount = .init(
                UInt64(configuration.displayCount ?? 1),
                ServedRange(
                    minimum: 1, maximum: UInt64(DisplaySpec.counts.upperBound), step: 1,
                    usual: UInt64(configuration.displayCount ?? 1)),
                off)
        }
        if let network = configuration.network {
            let now = NetworkChoice(network)
            let named = networks.map { NetworkChoice($0.spec.mode, name: $0.spec.name) }
            var choices = [NetworkChoice.nat, .vpnCompatible] + named
            if !choices.contains(now) { choices.append(now) }
            settings.network = .init(
                now.description, choices.map(\.option), off)
            settings.internetAccess = internetAccess(configuration.egress?.mode ?? .open, live)
        }
        if let sound = configuration.sound { settings.sound = .init(!sound.muted, live) }
        return settings
    }

    // An allowlist's rules are written at the Mac, so it is a choice only where there is one.
    private func internetAccess(_ mode: EgressMode, _ editing: ServedEditing) -> ServedSettings.Choice {
        var options: [ServedSettings.Choice.Option] = [
            .init(EgressMode.open.rawValue, .everything, title: "Everything"),
            .init(EgressMode.blocked.rawValue, .nothing, title: "Nothing"),
        ]
        if mode == .allowlist { options.insert(.init(mode.rawValue, .allowedSites, title: "Allowed Sites"), at: 1) }
        return .init(mode.rawValue, options, editing)
    }

    private func needsOff(_ machine: FoundMachine) -> ServedProblem? {
        if let problem = machine.problem(of: .changeSettings), machine.running.isEmpty { return problem }
        switch machine.condition.phase {
        case .stopped, .failed: return machine.problem(of: .changeSettings)
        case .suspended:
            return ServedProblem(
                .settingNeedsMachineOff,
                "“\(machine.name)” is suspended. Start it, then shut it down, to change this.", machine: machine.id)
        default:
            return ServedProblem(
                .settingNeedsMachineOff, "Shut down “\(machine.name)” to change this.", machine: machine.id)
        }
    }

    // Everything is checked before the first change, so that a refused request changes nothing.
    func change(_ machine: FoundMachine, _ patch: ServedSettingsPatch, ifMatch tag: String) async throws
        -> ServedSettings
    {
        let now = try await settings(of: machine)
        try check(tag, now, machine)
        var changes: [MachineSettingChange] = []
        var wrong: [ServedProblem.Field] = []
        func unknown(_ pointer: String) { wrong.append(.init(pointer, "“\(machine.name)” doesn’t have this setting.")) }
        func number(_ value: UInt64, _ setting: ServedSettings.Number?, _ pointer: String) throws -> Bool {
            guard let setting else {
                unknown(pointer)
                return false
            }
            guard setting.value != value else { return false }
            guard setting.range.holds(value) else {
                wrong.append(.init(pointer, "This isn’t among the values this Mac can give."))
                return false
            }
            return try isEditable(setting.editing)
        }
        func flag(_ value: Bool, _ setting: ServedSettings.Switch?, _ pointer: String) throws -> Bool {
            guard let setting else {
                unknown(pointer)
                return false
            }
            return try setting.isOn != value && isEditable(setting.editing)
        }
        if let name = patch.name, name != now.name.value, try isEditable(now.name.editing) {
            changes.append(.rename(name: name, hostName: nil))
        }
        if let starts = patch.startsAtLogin, try flag(starts, now.startsAtLogin, "/startsAtLogin") {
            changes.append(.startsAtLogin(starts))
        }
        if let count = patch.cpuCount, try number(UInt64(clamping: count), now.cpuCount, "/cpuCount") {
            changes.append(.cpuCount(count))
        }
        if let size = patch.memorySize, try number(size, now.memorySize, "/memoryBytes") {
            changes.append(.memorySize(size))
        }
        if let count = patch.displayCount, try number(UInt64(clamping: count), now.displayCount, "/displayCount") {
            changes.append(.displayCount(count))
        }
        if let sound = patch.sound, try flag(sound, now.sound, "/sound") {
            changes.append(.mute(!sound))
        }
        guard wrong.isEmpty else { throw ServedProblem.wrong(wrong) }
        for change in changes { _ = try await service.change(change, of: machine.reference) }
        return try await settings(of: try await find(machine.reference))
    }

    func changeNetwork(_ machine: FoundMachine, _ network: String?, _ access: String?, ifMatch tag: String)
        async throws -> ServedSettings
    {
        let now = try await settings(of: machine)
        try check(tag, now, machine)
        var changes: [MachineSettingChange] = []
        if let network, network != now.network?.value {
            guard let setting = now.network, setting.options.contains(where: { $0.value == network }),
                let choice = NetworkChoice(network)
            else { throw ServedProblem.wrong([.init("/network", "This Mac has no such network.")]) }
            if try isEditable(setting.editing) { changes.append(.network(choice)) }
        }
        if let access, access != now.internetAccess?.value {
            guard let setting = now.internetAccess, setting.options.contains(where: { $0.value == access }),
                let mode = EgressMode(rawValue: access)
            else { throw ServedProblem.wrong([.init("/internetAccess", "This isn’t among the choices.")]) }
            if try isEditable(setting.editing) { changes.append(.egress(.mode(mode))) }
        }
        for change in changes { _ = try await service.change(change, of: machine.reference) }
        return try await settings(of: try await find(machine.reference))
    }

    private func isEditable(_ editing: ServedEditing) throws -> Bool {
        if let problem = editing.problem { throw problem }
        return true
    }

    private func check(_ tag: String, _ settings: ServedSettings, _ machine: FoundMachine) throws {
        guard tag == settings.tag else {
            throw ServedProblem(
                .settingsChanged, "Somebody else changed the settings of “\(machine.name)”.", machine: machine.id)
        }
    }
}

extension NetworkChoice {
    fileprivate var option: ServedSettings.Choice.Option {
        switch self {
        case .nat: .init(description, .sharedWithMac, title: "Shared With the Mac")
        case .vpnCompatible: .init(description, .vpnCompatible, title: "VPN Compatible")
        case .shared(let name): .init(description, .network, name: name, title: name)
        case .hostOnly(let name):
            .init(description, .hostOnlyNetwork, name: name, title: "\(name), Without the Internet")
        }
    }
}

extension ServedRange {
    static func cpus(_ limits: ResourceLimits, usual: UInt64) -> ServedRange {
        ServedRange(
            minimum: UInt64(limits.cpuCounts.lowerBound), maximum: UInt64(limits.cpuCounts.upperBound), step: 1,
            usual: usual)
    }

    static func memory(_ limits: ResourceLimits, usual: UInt64) -> ServedRange {
        ServedRange(
            minimum: limits.memorySizes.lowerBound, maximum: limits.memorySizes.upperBound,
            step: ResourceLimits.mebibyte, usual: usual)
    }
}
