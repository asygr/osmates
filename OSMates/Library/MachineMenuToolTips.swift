import AppKit
import OSMatesInterface
import OSMatesPresentation

// A refused item of the Machine menu says why as its tooltip, which names the Mac a roaming machine is on (ADR-0260
// point 23). SwiftUI documents `help(_:)` as a view's help tag, and says nothing of a menu's items, so the items get
// AppKit's own `toolTip` each time the menu bar starts tracking.
@MainActor
enum MachineMenuToolTips {
    // The items given a tooltip, whose tooltip goes when the menu is another window's.
    private static let tipped = NSHashTable<NSMenuItem>.weakObjects()

    static func follow(_ library: LibraryModel) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { notification in
            let tracked = (notification.object as? NSMenu).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let menu = NSApp.mainMenu, tracked == ObjectIdentifier(menu) else { return }
                set(in: menu, for: library.selectedItem)
            }
        }
    }

    // The menu holds the library's items only while the library window is main: a paired Mac's machine window has
    // its own, and another window's are placeholders.
    private static func set(in mainMenu: NSMenu, for entry: LibraryEntry?) {
        for item in tipped.allObjects {
            item.toolTip = nil
        }
        tipped.removeAllObjects()
        guard let entry, NSApp.mainWindow?.identifier?.rawValue == OSMatesApp.libraryWindow,
            let machine = mainMenu.items.first(where: { $0.title == String(localized: "Machine") })?.submenu
        else { return }
        var reasons: [String: String] = [:]
        for item in entry.actions.items(in: .machineMenu).joined() {
            guard let refusal = item.refusal, let reason = OverviewWords.reason(refusal, of: entry) else { continue }
            reasons[LibraryWords.title(of: item.action, hasDisc: entry.disc != nil)] = reason
        }
        for item in machine.items {
            guard let reason = reasons[item.title] else { continue }
            item.toolTip = reason
            tipped.add(item)
        }
    }
}
