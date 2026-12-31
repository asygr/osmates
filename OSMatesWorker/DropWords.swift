import OSMatesApplication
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

    static func done(_ result: AndroidDrop.Result) -> String? {
        switch (result.installed > 0, result.copied) {
        case (true, 0): String(localized: "Installed the app")
        case (true, let copied): String(localized: "Installed the app and copied \(copied) files to Downloads")
        case (false, 0): nil
        case (false, let copied): String(localized: "Copied \(copied) files to Downloads")
        }
    }
}
