import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import UniformTypeIdentifiers

extension HomeFolder {
    var title: LocalizedStringResource {
        switch self {
        case .home: "Home"
        case .downloads: "Downloads"
        case .documents: "Documents"
        case .desktop: "Desktop"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .downloads: "arrow.down.circle"
        case .documents: "doc"
        case .desktop: "menubar.dock.rectangle"
        }
    }
}

extension MachineFile {
    var symbol: String {
        switch kind {
        case .folder: "folder"
        case .link: "link"
        case .other: "questionmark.square.dashed"
        case .file:
            switch UTType(filenameExtension: (name as NSString).pathExtension) {
            case let type? where type.conforms(to: .image): "photo"
            case let type? where type.conforms(to: .movie): "film"
            case let type? where type.conforms(to: .audio): "waveform"
            case let type? where type.conforms(to: .archive): "archivebox"
            case let type? where type.conforms(to: .text): "doc.text"
            default: "doc"
            }
        }
    }

    // Under its name.
    var facts: String {
        switch kind {
        case .link: String(localized: "Link", comment: "A symbolic link in a machine’s folder")
        case .other: String(localized: "Can’t be opened here", comment: "Neither a file nor a folder")
        case .file, .folder:
            [modifiedAt?.shortDay, sizeBytes.map(Sizes.disk)].compactMap(\.self).joined(separator: " · ")
        }
    }
}

extension Date {
    fileprivate var shortDay: String {
        let isThisYear = Calendar.current.isDate(self, equalTo: .now, toGranularity: .year)
        return Calendar.current.isDateInToday(self)
            ? formatted(.dateTime.hour().minute())
            : formatted(isThisYear ? .dateTime.month().day() : .dateTime.year().month().day())
    }
}

@MainActor extension FileTransfers.Transfer {
    // Under its name. `mac` is nil once it is gone.
    func status(machine: String, mac: PairedMac?) -> String {
        switch state {
        case .waiting: String(localized: "Waiting", comment: "A file that is sent after another one")
        case .running:
            switch (direction, progress.total) {
            case (.toMachine, let total?):
                String(localized: "Sending \(Sizes.disk(progress.bytes)) of \(Sizes.disk(total))")
            case (.toMachine, nil): String(localized: "Sending")
            case (.fromMachine, let total?):
                String(localized: "Downloading \(Sizes.disk(progress.bytes)) of \(Sizes.disk(total))")
            case (.fromMachine, nil): String(localized: "Downloading")
            }
        case .arrived: String(localized: "On this \(Device.name) until you remove it")
        case .failed(let failure): failure.text(machine: machine, mac: mac)
        }
    }
}

@MainActor extension TransferFailure {
    func text(machine: String, mac: PairedMac?) -> String {
        switch self {
        case .noSpace: String(localized: "This \(Device.name) is full.")
        case .fileUnavailable: String(localized: "The file can’t be read on this \(Device.name).")
        case .mac(let failure): ProblemWords(failure, machine: machine, mac: mac).sentence
        }
    }
}

extension ProblemWords {
    // In one line of a row.
    fileprivate var sentence: String { "\(String(localized: title)). \(detail)" }
}
