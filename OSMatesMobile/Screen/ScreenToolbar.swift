import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesScreenViewer
import SwiftUI

struct ScreenToolbar: ToolbarContent {
    @Bindable var controls: ScreenControls
    let place: ScreenPage.Place
    @Binding var touch: TouchMode
    @Binding var hasSound: Bool
    @Environment(Navigation.self) private var navigation: Navigation?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var hasWindows
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var model: ScreenModel { controls.model }

    var body: some ToolbarContent {
        if place == .cover {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
            }
        }
        ToolbarItem(placement: .primaryAction) { ControlButton(model: model) }
        if model.isInControl {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Keyboard", systemImage: "keyboard") { controls.isTyping.toggle() }
                    .disabled(!model.takesInput)
                if model.isTouchscreen {
                    AndroidButtons(model: model).disabled(!model.takesInput)
                } else {
                    Button(touch.switchTitle, systemImage: touch.symbol) { touch = touch.other }
                }
                SendKeysMenu(model: model).disabled(!model.takesInput)
            }
        }
        if model.hasScreen {
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Menu("More", systemImage: "ellipsis") { more }
            }
        }
    }

    @ViewBuilder private var more: some View {
        Section {
            if model.isInControl {
                PasteButton(payloadType: String.self) { texts in
                    guard let text = texts.first else { return }
                    Task { @MainActor in await model.paste(text) }
                }
                .disabled(!model.takesInput)
            }
            Button("Copy from Machine", systemImage: "doc.on.doc") { Task { await controls.copy() } }
                .disabled(!model.canCopy)
        }
        Section {
            if model.viewer.displays.count > 1 { DisplayPicker(model: model) }
            Toggle("Play Sound", systemImage: "speaker.wave.2", isOn: $hasSound)
        }
        Section {
            if hasWindows, place != .window {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    openWindow(value: model.reference)
                    if place == .cover { dismiss() }
                }
            }
            if place == .column {
                Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
                    navigation?.fullScreen = model.reference
                }
            }
            Button("Hide Controls", systemImage: "eye.slash") {
                withAnimation(reducesMotion ? nil : .default) { controls.areShown = false }
            }
        }
    }
}

struct ControlButton: View {
    // Keys of their own, as the bar has room for a short word only.
    private static let take = LocalizedStringResource(
        "control.take.short", defaultValue: "Take Control",
        comment: "A button beside the machine’s name; keep it short")
    private static let giveBack = LocalizedStringResource(
        "control.return.short", defaultValue: "Return Control",
        comment: "A button beside the machine’s name; keep it short")

    let model: ScreenModel

    var body: some View {
        if model.canTakeControl {
            Button(Self.take) { Task { await model.takeControl() } }
                .buttonStyle(.glassProminent)
                .disabled(model.isChangingControl)
                .accessibilityLabel("Take Control")
        } else if model.canReturnControl {
            Button(Self.giveBack) { Task { await model.returnControl() } }
                .disabled(model.isChangingControl)
                .accessibilityLabel("Return Control")
        }
    }
}

private struct AndroidButtons: View {
    let model: ScreenModel

    var body: some View {
        Button("Back", systemImage: "chevron.backward") { model.tap(KeyUsage.androidBack) }
        Button("Home", systemImage: "house") { model.tap(KeyUsage.androidHome) }
        Button("Recents", systemImage: "square.on.square") { model.tap(KeyUsage.androidRecents) }
    }
}

struct SendKeysMenu: View {
    let model: ScreenModel

    var body: some View {
        if let combinations = model.details?.keyCombinations, !combinations.isEmpty {
            Menu("Send Keys", systemImage: "command") {
                ForEach(combinations, id: \.self) { combination in
                    Button {
                        model.send(combination)
                    } label: {
                        Text(verbatim: combination.title)
                    }
                }
            }
        }
    }
}

private struct DisplayPicker: View {
    let model: ScreenModel

    var body: some View {
        Picker("Display", systemImage: "display.2", selection: chosen) {
            ForEach(Array(model.viewer.displays.enumerated()), id: \.element.id) { index, display in
                Text("Display \(index + 1)").tag(display.id)
            }
        }
        .pickerStyle(.menu)
    }

    private var chosen: Binding<UInt8> {
        Binding {
            model.viewer.displayID ?? 0
        } set: {
            model.viewer.show(display: $0)
        }
    }
}

// The same in an iPad's menu bar.
struct ScreenCommands: View {
    let controls: ScreenControls?
    @AppStorage(ScreenSettings.touch) private var touch = TouchMode.standard
    @AppStorage(ScreenSettings.sound) private var hasSound = false

    private var takesInput: Bool { controls?.model.takesInput == true }

    var body: some View {
        if let controls {
            ControlCommand(model: controls.model)
            Divider()
            Button(controls.isTyping ? "Hide Keyboard" : "Show Keyboard", systemImage: "keyboard") {
                controls.isTyping.toggle()
            }
            .disabled(!takesInput)
            if controls.model.isTouchscreen {
                AndroidButtons(model: controls.model).disabled(!takesInput)
            } else {
                Picker("Touch", systemImage: touch.symbol, selection: $touch) {
                    ForEach(TouchMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            SendKeysMenu(model: controls.model).disabled(!takesInput)
            Divider()
            Button("Copy from Machine", systemImage: "doc.on.doc") { Task { await controls.copy() } }
                .disabled(!controls.model.canCopy)
            Toggle("Play Sound", systemImage: "speaker.wave.2", isOn: $hasSound)
            Button(controls.areShown ? "Hide Controls" : "Show Controls", systemImage: "eye") {
                controls.areShown.toggle()
            }
        } else {
            Button("Take Control") {}.disabled(true)
        }
    }
}

private struct ControlCommand: View {
    let model: ScreenModel

    var body: some View {
        if model.canReturnControl {
            Button("Return Control") { Task { await model.returnControl() } }
                .disabled(model.isChangingControl)
        } else {
            Button("Take Control") { Task { await model.takeControl() } }
                .disabled(!model.canTakeControl || model.isChangingControl)
        }
    }
}
