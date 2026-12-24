import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftTerm
import SwiftUI

// A shell and the view that shows it. They outlive the page, whose width can change under them.
@Observable @MainActor final class TerminalSession: Identifiable {
    let model: TerminalModel
    @ObservationIgnored let view: ShellView
    // They go with the next key.
    var hasControl = false { didSet { view.controlModifier = hasControl } }
    var hasAlt = false { didSet { view.metaModifier = hasAlt } }
    var isTyping = false
    // A link in the output that the person tapped. What it shows and where it leads can differ.
    var link: URL?

    init(_ reference: MachineReference, in library: LibraryModel) {
        model = TerminalModel(reference, in: library)
        view = ShellView()
        view.session = self
        view.terminalDelegate = self
        model.show = { [weak view] in view?.show($0) }
    }

    func tap(_ key: Keystroke) {
        model.write(
            key.bytes(isControl: hasControl, isAlt: hasAlt, isApplication: view.getTerminal().applicationCursor))
        (hasControl, hasAlt) = (false, false)
    }

    // A new shell on an empty page.
    func reopen() {
        view.getTerminal().resetToInitialState()
        view.setNeedsDisplay()
        model.open()
    }

    func close() {
        _ = view.resignFirstResponder()
        model.close()
    }
}

extension TerminalSession: @MainActor TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) { model.write(Data(data)) }

    func setTerminalTitle(source: TerminalView, title: String) { model.title = title }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        self.link = url
    }

    // A program in the machine neither reads nor changes this device's clipboard.
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }

    // The view itself says its size once it is laid out.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

// The terminals of a window. Each stays until the person closes it, so that a look at another page ends nothing.
@Observable @MainActor final class TerminalShelf {
    private(set) var sessions: [MachineReference: TerminalSession] = [:]

    func session(of machine: MachineReference) -> TerminalSession? { sessions[machine] }

    func open(_ machine: MachineReference, in library: LibraryModel) {
        if sessions[machine] == nil { sessions[machine] = TerminalSession(machine, in: library) }
    }

    func close(_ machine: MachineReference) { sessions.removeValue(forKey: machine)?.close() }

    // Nil while nobody knows which Macs there are.
    func close(ofMacsBut macs: Set<String>?) {
        guard let macs else { return }
        for machine in sessions.keys where !macs.contains(machine.macID) { close(machine) }
    }

    func closeAll() {
        for machine in sessions.keys { close(machine) }
    }
}
