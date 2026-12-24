import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesScreenViewer
import SwiftUI

// What the toolbar, the menu bar and the screen itself share about one open screen.
@Observable @MainActor final class ScreenControls {
    let model: ScreenModel
    let layer = ScreenLayer()
    var isTyping = false
    var areShown = true

    init(_ reference: MachineReference, in library: LibraryModel) {
        model = ScreenModel(reference, in: library, renderer: layer, sound: SoundPlayer())
    }

    func copy() async {
        guard let text = await model.copy() else { return }
        // It stays on this device: a machine's clipboard can hold a password.
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]], options: [.localOnly: true])
    }
}

extension FocusedValues {
    @Entry var screen: ScreenControls?
}

enum ScreenSettings {
    static let touch = "screenTouch"
    static let sound = "screenSound"
}

// A person can watch an agent work without touching anything.
@MainActor enum KeepAwake {
    private static var screens: Set<ObjectIdentifier> = []

    static func set(_ controls: ScreenControls, _ isAwake: Bool) {
        if isAwake { screens.insert(ObjectIdentifier(controls)) } else { screens.remove(ObjectIdentifier(controls)) }
        UIApplication.shared.isIdleTimerDisabled = !screens.isEmpty
    }
}
