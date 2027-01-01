import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation

// A drop on an Android machine's window, under its title.
enum DropWords {
    static func step(_ step: AndroidDrop.Step) -> String {
        switch step {
        case .copying(let fraction?): String(localized: "Copying to Downloads: \(Formats.percent(fraction))")
        case .copying(nil): String(localized: "Copying to Downloads")
        case .installing(let fraction?): String(localized: "Installing the app: \(Formats.percent(fraction))")
        case .installing(nil): String(localized: "Installing the app")
        }
    }

    // Nil when nothing needs saying.
    static func done(_ result: DropResult) -> String? {
        result.effect == .none
            ? String(localized: "Nothing in the guest took the dropped files") : result.leftOutLinks.map(leftOut)
    }

    static func done(_ result: AndroidDrop.Result) -> String? {
        let phrases = [stored(result), result.leftOutLinks.map(leftOut)].compactMap(\.self)
        return phrases.isEmpty ? nil : phrases.joined(separator: ", ")
    }

    private static func leftOut(_ links: SymbolicLinks) -> String {
        String(
            localized: "\(links.count) symbolic links left out",
            comment: "Under the machine's name after a drop, alone or after what was copied")
    }

    private static func stored(_ result: AndroidDrop.Result) -> String? {
        switch (result.installed > 0, result.copied) {
        case (true, 0): String(localized: "Installed the app")
        case (true, let copied): String(localized: "Installed the app and copied \(copied) files to Downloads")
        case (false, 0): nil
        case (false, let copied): String(localized: "Copied \(copied) files to Downloads")
        }
    }
}
