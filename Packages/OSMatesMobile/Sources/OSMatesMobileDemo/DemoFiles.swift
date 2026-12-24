import Foundation
import OSMatesFakeMac

extension FakeContents {
    // The same for each machine that can run.
    mutating func addDemoFiles(until now: Date) {
        let home = Self.demoHome(until: now)
        var folders = ["home": home]
        for (folder, name) in [("downloads", "Downloads"), ("desktop", "Desktop"), ("documents", "Documents")] {
            folders[folder] = home.reduce(into: [:]) { files, file in
                guard file.key.hasPrefix(name + "/") else { return }
                files[String(file.key.dropFirst(name.count + 1))] = file.value
            }
        }
        for machine in machines where !machine.summary.isTemplate { files[machine.summary.id] = folders }
    }

    private static func demoHome(until now: Date) -> [String: FakeFile] {
        func text(_ text: String, _ hours: Double) -> FakeFile {
            FakeFile(.data(Data(text.utf8)), modifiedAt: now - hours * 3600)
        }
        func bytes(_ count: Int, _ hours: Double) -> FakeFile {
            FakeFile(.data(Data(repeating: 0, count: count)), modifiedAt: now - hours * 3600)
        }
        func folder(_ hours: Double) -> FakeFile { FakeFile(.folder, modifiedAt: now - hours * 3600) }
        let log = (1...4000).map { "[\($0)/4000] Compiling\n" }.joined()
        return [
            "Desktop": folder(30), "Documents": folder(52), "Downloads": folder(1), "Projects": folder(3),
            "Downloads/build.log": text(log, 1), "Downloads/reports": folder(26),
            "Downloads/reports/coverage.html": text("<h1>87.2%</h1>\n", 26),
            "Downloads/reports/tests.xml": text("<testsuites tests=\"412\" failures=\"0\"/>\n", 26),
            "Downloads/nightly.tar.gz": bytes(6 << 20, 8),
            "Downloads/screenshot.png": bytes(310_000, 5),
            "Documents/release-notes.md": text("# 2.4\n\n- Faster search\n- Fixed a crash on launch\n", 52),
            "Projects/web": folder(3), "Projects/web/README.md": text("# web\n", 3),
        ]
    }
}
