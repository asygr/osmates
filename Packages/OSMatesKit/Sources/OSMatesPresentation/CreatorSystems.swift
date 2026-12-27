import OSMatesDomain

// One row of New Machine's list: a distribution with its desktop and its servers, or any other choice by itself
// (ADR-0258).
public struct CreatorSystem: Identifiable, Hashable, Sendable {
    public enum Group: Hashable, Sendable, CaseIterable {
        case linux, windows, macOS, other
    }

    public let id: String
    public let group: Group
    // A distribution's desktop first, then the servers made from its cloud image, then those from its ISO.
    public let choices: [MachineCreatorModel.Choice]

    static let linuxFileID = "linux-file"
    // As most people look for them; a distribution not named here comes after.
    private static let distributions = ["Ubuntu", "Debian", "Fedora", "Omarchy", "CentOS Stream", "openSUSE Leap"]

    static func systems(of choices: [MachineCreatorModel.Choice]) -> [CreatorSystem] {
        var order: [String] = []
        var rows: [String: [MachineCreatorModel.Choice]] = [:]
        for choice in choices {
            let id = rowID(of: choice)
            if rows[id] == nil { order.append(id) }
            rows[id, default: []].append(choice)
        }
        let ranks = Dictionary(uniqueKeysWithValues: distributions.enumerated().map { ($1, $0) })
        return order.enumerated().sorted { first, second in
            let ranks = (
                ranks[first.element] ?? distributions.count + first.offset,
                ranks[second.element] ?? distributions.count + second.offset
            )
            return ranks.0 < ranks.1
        }.map { _, id in
            let choices = rows[id, default: []]
            return CreatorSystem(
                id: id, group: group(of: choices[0]),
                choices: choices.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
                    .map(\.element))
        }
    }

    private static func rowID(of choice: MachineCreatorModel.Choice) -> String {
        switch choice.template.source {
        case .cloudImage where choice.template.system == .linux: choice.template.machineName
        case .diskImage, .installerDisc: linuxFileID
        default: choice.id
        }
    }

    private static func rank(_ choice: MachineCreatorModel.Choice) -> Int {
        switch choice.template.source {
        case .installerDisc: 0
        case .diskImage: 1
        default: choice.template.isDesktop ? 0 : choice.template.installer == nil ? 1 : 2
        }
    }

    private static func group(of choice: MachineCreatorModel.Choice) -> Group {
        if choice.isImport { return .other }
        return switch choice.template.system {
        case .linux: .linux
        case .windows: .windows
        case .macOS: .macOS
        case .freeBSD, .android: .other
        }
    }
}

extension MachineCreatorModel {
    // What the list shows as selected: a row's id, a template's or an image's.
    public var selectedRow: String? {
        guard step == .configure else { return nil }
        if let chosenTemplate { return Self.id(of: chosenTemplate) }
        if let chosenImage { return Self.id(of: chosenImage) }
        return selectedSystem?.id
    }

    public var selectedSystem: CreatorSystem? {
        guard let choice else { return nil }
        return systems.first { $0.choices.contains(choice) }
    }

    // Chooses the row's first choice; a row already chosen keeps its form.
    public func select(row: String) {
        guard row != selectedRow else { return }
        if let system = systems.first(where: { $0.id == row }) {
            choose(system.choices[0])
        } else {
            choose(id: row)
        }
    }

    // The form New Machine opens with.
    public func selectFirst() {
        guard step == .chooseSystem, openedFile == nil, let first = systems.first else { return }
        choose(first.choices[0])
    }

    // The page asks for the account of a system that signs in with a password; a server's is optional.
    public var asksPassword: Bool {
        guard chosenTemplate == nil, chosenImage == nil, !isImport, let template else { return false }
        return takesPassword && (template.needsPassword || template.system == .macOS)
    }

    // The problems of what the page doesn't ask, which it shows beside Customize….
    public var hiddenProblems: [MachineRequestProblem] {
        var asked: Set<MachineRequestProblem.Field> = [.name, .installationFile, .image]
        if asksPassword {
            asked.formUnion([.user, .password, .passwordConfirmation])
        }
        return problems.filter { problem in
            // The page says there is too little room already.
            if estimate?.isEnough == false, case .diskLargerThanFreeSpace = problem.reason { return false }
            return !asked.contains(problem.field)
        }
    }
}
