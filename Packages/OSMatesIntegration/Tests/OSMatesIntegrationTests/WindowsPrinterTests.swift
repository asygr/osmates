import Foundation
import OSMatesDomain
import Testing

// Started without a window, so its document waits and nobody answers a print panel (ADR-0293).
extension IntegrationTests.Windows {
    private static let ippPrinter = "(Get-Printer | Where-Object DriverName -eq 'Microsoft IPP Class Driver')"
    private static let defaultPrinter = "(Get-CimInstance Win32_Printer | Where-Object Default).Name"

    func checksTheMacPrinter(_ run: WindowsRun) async throws {
        let (environment, name) = (run.environment, run.name)
        try await run.stops()
        try await run.startsAlone(name, "--no-window", "--wait", "agent")
        try await run.showsTheDesktop()
        func printers() throws -> String {
            try environment.guestOutput(
                name, "powershell.exe", "-NoProfile", "-Command", "@(\(Self.ippPrinter)).Count")
        }
        try #require(try printers() == "0", "the machine has no IPP printer yet")
        let former = try desktop(name, Self.defaultPrinter, in: environment)

        try IntegrationEnvironment.run(environment.cli, ["vm", "set", name, "--mac-printer"])
        defer { _ = try? IntegrationEnvironment.run(environment.cli, ["vm", "set", name, "--no-mac-printer"]) }
        #expect(
            try await environment.eventually(timeout: .seconds(120)) { try printers() == "1" },
            "Windows has the Mac's printer")
        #expect(
            try await environment.eventually(timeout: .seconds(30)) {
                try desktop(name, Self.defaultPrinter, in: environment) == former
            }, "the default printer stays \(former)")

        _ = try desktop(name, "'Hello' | Out-Printer -Name \(Self.ippPrinter).Name", in: environment)
        #expect(
            try await environment.eventually(timeout: .seconds(90)) {
                try environment.run(environment.cli, "vm", "events", name).contains(
                    "waits for the machine's window to be printed")
            }, "the document waits")
        _ = try environment.guestOutput(
            name, "powershell.exe", "-NoProfile", "-Command",
            "\(Self.ippPrinter) | Get-PrintJob | Remove-PrintJob")
        #expect(
            try await environment.eventually(timeout: .seconds(60)) {
                try environment.run(environment.cli, "vm", "events", name).contains("was taken back by the machine")
            }, "a document cancelled in Windows no longer waits")

        try IntegrationEnvironment.run(environment.cli, ["vm", "set", name, "--no-mac-printer"])
        #expect(
            try await environment.eventually(timeout: .seconds(120)) { try printers() == "0" },
            "the printer goes with the setting")
        try await run.stops()
        try await run.startsAlone(name, run.windowOptions + ["--wait", "agent"])
        try await run.showsTheDesktop()
    }
}
