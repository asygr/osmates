import Foundation
import Testing

@testable import OSMatesInterface

// The sidebar's search over the index, in US English (ADR-0217).
@Suite struct SettingsSearchTests {
    let search = SettingsSearch(locale: Locale(identifier: "en_US"))

    private func found(_ query: String) -> [SettingsItem] {
        search.results(for: query).flatMap(\.items)
    }

    @Test func everyPaneHasItemsInSidebarOrder() {
        let panes = SettingsItem.allCases.map(\.pane)
        #expect(Set(panes) == Set(SettingsPane.allCases))
        #expect(panes == panes.sorted { $0.index < $1.index })
        #expect(Set(SettingsItem.allCases.map(\.rawValue)).count == SettingsItem.allCases.count)
        #expect(Set(SettingsItem.allCases.map { String(localized: $0.title) }).count == SettingsItem.allCases.count)
    }

    @Test func aWordFindsTheSettingItNames() {
        #expect(found("menu") == [.menuBarExtra])
        #expect(found("time machine") == [.backUpMachines])
        #expect(found("tailscale") == [.tailnetBrowser])
        #expect(found("token") == [.remoteTokens])
        #expect(found("ssh") == [.sshByName])
        #expect(found("downloaded") == [.downloadedImages])
        #expect(found("bitlocker") == [.recoveryKey])
    }

    @Test func aPaneNameListsAllItHolds() {
        #expect(
            found("remote") == [
                .remoteThisMac, .remoteThisNetwork, .pairedDevices, .pairedMacs, .tailnetBrowser, .cloudClients,
                .remoteTokens,
            ])
        #expect(found("general") == [.menuBarExtra, .quitChoice, .recoveryKey, .backgroundService])
        #expect(found("privacy") == [.crashReports, .usageStatistics, .sentReports])
        #expect(
            search.results(for: "updates").first { $0.pane == .updates }?.items == [
                .version, .automaticChecks, .automaticDownloads, .betaVersions, .newerRelease, .checkNow,
            ])
    }

    @Test func aPaneNameNarrowsWithAnotherWord() {
        #expect(found("updates beta") == [.betaVersions])
        #expect(found("privacy usage") == [.usageStatistics])
    }

    @Test func onlyWhatThePanesShowIsFound() {
        let shown = SettingsItem.allCases.filter { $0 != .pairedDevices }
        let search = SettingsSearch(entries: shown, locale: Locale(identifier: "en_US"))
        #expect(found("ipad") == [.pairedDevices])
        #expect(search.results(for: "ipad").isEmpty)
    }

    @Test func nothingIsFoundForAnUnknownWord() {
        #expect(search.results(for: "zzz").isEmpty)
        #expect(search.results(for: "").isEmpty)
        #expect(search.results(for: "  ").isEmpty)
    }

    // "in" begins "in", "include" and "install", and is inside "settings" and "machines", which don't count.
    @Test func aWordMatchesWordBeginningsOnly() {
        let items = found("in")
        #expect(items.contains(.menuBarExtra))
        #expect(items.contains(.betaVersions))
        #expect(items.contains(.automaticDownloads))
        #expect(!items.contains(.quitChoice))
        #expect(!items.contains(.remoteTokens))
        #expect(found("achines").isEmpty)
    }

    @Test func caseAndDiacriticsAreIgnored() {
        #expect(found("TIME MACHINE") == [.backUpMachines])
        #expect(found("tîme mächine") == [.backUpMachines])
    }

    // A Mac in Vietnamese finds a setting by its Vietnamese words, typed with or without their marks, and by the English.
    @Test func aTranslatedTitleIsFoundInBothLanguages() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SettingsSearchTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        for (language, text) in ["en": "Disk image", "vi": "Ảnh đĩa"] {
            let table = folder.appending(path: "\(language).lproj/Localizable.strings")
            try FileManager.default.createDirectory(
                at: table.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(["Disk image": text]).write(to: table)
        }
        let title = LocalizedStringResource(
            "Disk image", locale: Locale(identifier: "vi"), bundle: .atURL(folder))
        #expect(SettingsSearch<SettingsItem>.words(of: title) == ["Anh", "dia", "Disk", "image"])
        #expect(SettingsSearch<SettingsItem>.words("Ổ đĩa") == ["O", "dia"])
    }

    // The likeliest first is the pane's own order: panes as the sidebar lists them, items as the pane shows them.
    @Test func resultsComeInSidebarOrder() {
        let results = search.results(for: "connect")
        #expect(results.map(\.pane) == [.agents, .remote])
        #expect(results.last?.items == [.remoteThisNetwork, .pairedMacs, .cloudClients])
        let reports = search.results(for: "reports")
        #expect(reports.map(\.pane) == [.privacy])
        #expect(reports.first?.items == [.crashReports, .sentReports])
    }

    @Test func namesKnownAtRunTimeFindTheirItem() {
        let apps = SettingsSearch(extraWords: [.agentApps: ["Cursor", "Zed"]], locale: Locale(identifier: "en_US"))
        #expect(apps.results(for: "cursor").flatMap(\.items) == [.agentApps])
        #expect(found("cursor").isEmpty)
    }
}

extension SettingsPane {
    fileprivate var index: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }
}
