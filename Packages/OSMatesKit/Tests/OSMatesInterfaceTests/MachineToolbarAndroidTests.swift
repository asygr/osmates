import AppKit
import OSMatesDomain
import OSMatesPresentation
import Testing

@testable import OSMatesInterface

// Android's buttons in the window's toolbar, in place of the Keys menu.
@MainActor
@Suite struct MachineToolbarAndroidTests {
    @Test func showsAndroidsButtons() throws {
        let traits = MachineTraits(engine: .hypervisor, system: .android)
        let toolbar = MachineToolbar(trailing: [], buttons: traits.sendKeys, keysMenu: { NSMenu() })
        let bar = NSToolbar(identifier: "tests")
        let items = toolbar.toolbarDefaultItemIdentifiers(bar).compactMap {
            toolbar.toolbar(bar, itemForItemIdentifier: $0, willBeInsertedIntoToolbar: true) as? SendKeysToolbarItem
        }
        #expect(items.map(\.label) == ["Back", "Home", "Recents", "Volume Up", "Volume Down", "Power"])
        #expect(items.map { $0.visibilityPriority == .high } == [true, true, true, false, false, false])
        #expect(items.allSatisfy { $0.image != nil && $0.action == #selector(MachineWindowActions.sendKeys(_:)) })
        #expect(Set(items.map(\.itemIdentifier)).isSubset(of: toolbar.toolbarAllowedItemIdentifiers(bar)))
        #expect(!toolbar.toolbarDefaultItemIdentifiers(bar).contains(MachineToolbar.keys))
        #expect(!traits.capturesPointer && !traits.hasClipboard && traits.hasCamera && traits.hasSound)
    }

    @Test func otherMachinesKeepTheKeysMenu() {
        let toolbar = MachineToolbar(trailing: [], keysMenu: { NSMenu() })
        #expect(toolbar.toolbarDefaultItemIdentifiers(NSToolbar(identifier: "tests")).contains(MachineToolbar.keys))
    }
}
