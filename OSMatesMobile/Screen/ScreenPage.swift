import OSMatesMobileDomain
import OSMatesMobilePresentation
import OSMatesScreenViewer
import SwiftUI

// A machine's screen: over the whole window, in the column beside the list, or in a window of its own.
struct ScreenPage: View {
    enum Place {
        case cover, column, window

        // Black has no edge on an OLED screen. Beside the list it would darken the sidebar over it.
        var background: Color { self == .column ? Color(.systemBackground) : .black }
    }

    let reference: MachineReference
    let place: Place
    @Environment(AppModel.self) private var app
    @State private var controls: ScreenControls?

    var body: some View {
        Group {
            if let controls { ScreenBody(controls: controls, place: place) } else { place.background.ignoresSafeArea() }
        }
        .preferredColorScheme(place == .column ? nil : .dark)
        .onAppear {
            guard controls == nil else { return }
            let new = ScreenControls(reference, in: app.library)
            controls = new
            #if DEBUG
                if let scene = StagedScene.current { Task { await scene.stage(new) } }
            #endif
        }
    }
}

private struct ScreenBody: View {
    @Bindable var controls: ScreenControls
    let place: ScreenPage.Place
    @Environment(AppModel.self) private var app
    @Environment(Navigation.self) private var navigation: Navigation?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @AppStorage(ScreenSettings.touch) private var touch = TouchMode.standard
    @AppStorage(ScreenSettings.sound) private var hasSound = false

    private var model: ScreenModel { controls.model }
    // A phone on its side: the picture gets all of the height, under the bars.
    private var isShort: Bool { height == .compact }
    // The same machine's screen covers this one.
    private var isCovered: Bool { place == .column && navigation?.fullScreen != nil }
    private var isOpen: Bool { scenePhase != .background && !isCovered }

    var body: some View {
        GeometryReader { proxy in
            ScreenCanvas(
                model: model, layer: controls.layer, still: still, insets: insets(proxy.safeAreaInsets),
                bars: bars(proxy.safeAreaInsets), touch: touch, fillsWidth: isShort && controls.isTyping,
                isTyping: $controls.isTyping
            )
            .modifier(ScreenAccessibility(controls: controls))
            .ignoresSafeArea()
        }
        .background { place.background.ignoresSafeArea() }
        .overlay { ScreenCoverView(model: model, macName: macName, place: place) }
        .overlay(alignment: .top) {
            GlassEffectContainer {
                VStack {
                    ArrivedQuestionView()
                    ScreenNoticeView(model: model)
                }
                .padding()
            }
        }
        #if DEBUG
            .overlay(alignment: .top) { ReceivedInputView() }
        #endif
        .overlay(alignment: .bottomTrailing) { showControlsButton }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if controls.isTyping, model.isInControl { KeyRow(controls: controls) }
        }
        // Over the picture a bare title could not be read.
        .navigationTitle(isShort ? Text(verbatim: "") : Text(verbatim: model.summary?.name ?? ""))
        .navigationSubtitle(Text(verbatim: isShort ? "" : model.status))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ScreenToolbar(controls: controls, place: place, touch: $touch, hasSound: $hasSound) }
        .toolbarVisibility(controls.areShown ? .automatic : .hidden, for: .navigationBar)
        // Where the keyboard doesn't cover it, as on an iPhone Duo, it would lie over the keys.
        .toolbarVisibility(controls.areShown && !controls.isTyping ? .automatic : .hidden, for: .bottomBar)
        .persistentSystemOverlays(controls.areShown ? .automatic : .hidden)
        .statusBarHidden(isShort || !controls.areShown)
        .focusedSceneValue(\.screen, controls)
        .onChange(of: isOpen, initial: true) { isOpen ? open() : close() }
        .onChange(of: isOpen && model.isWatching, initial: true) { KeepAwake.set(controls, isOpen && model.isWatching) }
        .onChange(of: scenePhase) { if scenePhase != .active { model.viewer.letGo() } }
        .onDisappear(perform: close)
        .onChange(of: hasSound, initial: true) { model.viewer.setSound(hasSound) }
        .onChange(of: model.wake) { model.didWake() }
        .onChange(of: model.isInControl) { _, isInControl in
            model.controlChanged(to: isInControl)
            if !isInControl { controls.isTyping = false }
        }
        .onChange(of: model.viewer.didLoseInput) { model.inputWasLost() }
        .task(id: model.wake) { await model.readDetails() }
    }

    private var macName: String { app.library.mac(model.reference.macID)?.mac.name ?? "" }

    private var still: UIImage? {
        model.viewer.hasPicture
            ? nil : app.library.pictures.png(of: model.reference).flatMap(UIImage.init(data:))
    }

    // On a phone's side the bars float over the picture, and only the keyboard takes room from it.
    private func insets(_ safe: EdgeInsets) -> EdgeInsets {
        guard isShort else { return safe }
        return EdgeInsets(top: 0, leading: 0, bottom: controls.isTyping ? safe.bottom : 0, trailing: 0)
    }

    // The picture can be pulled out from under them.
    private func bars(_ safe: EdgeInsets) -> EdgeInsets {
        guard isShort, controls.areShown else { return EdgeInsets() }
        return EdgeInsets(top: safe.top, leading: 0, bottom: controls.isTyping ? 0 : safe.bottom, trailing: 0)
    }

    private func open() {
        if model.viewer.phase == .paused { model.viewer.start() }
    }

    private func close() {
        model.viewer.letGo()
        model.viewer.pause()
        KeepAwake.set(controls, false)
    }

    @ViewBuilder private var showControlsButton: some View {
        if !controls.areShown {
            Button("Show Controls", systemImage: "eye") {
                withAnimation(reducesMotion ? nil : .default) { controls.areShown = true }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .padding()
        }
    }
}

// VoiceOver reads the picture as one thing. With control its fingers can go to the machine.
private struct ScreenAccessibility: ViewModifier {
    let controls: ScreenControls
    private var model: ScreenModel { controls.model }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Screen of “\(model.summary?.name ?? "")”")
            .accessibilityValue(Text(verbatim: model.status))
            .accessibilityDirectTouch(model.isInControl, options: .requiresActivation)
            .accessibilityActions {
                if model.isInControl {
                    Button("Click") { model.viewer.click(.left) }
                    Button("Right Click") { model.viewer.click(.right) }
                    Button("Press Escape") { model.tap(KeyUsage.escape) }
                    Button("Press Return") { model.tap(KeyUsage.return) }
                }
                if !controls.areShown { Button("Show Controls") { controls.areShown = true } }
            }
    }
}

private struct ScreenCoverView: View {
    let model: ScreenModel
    let macName: String
    let place: ScreenPage.Place
    @Environment(\.dismiss) private var dismiss

    // The system opens a window of its own again after a restart, with nothing else in it.
    private var canClose: Bool { place == .window && model.cover == .machineGone }

    var body: some View {
        if let cover = model.cover {
            let words = cover.words(mac: macName, isInControl: model.isInControl)
            if cover.isWatchable {
                HStack {
                    ProgressView()
                    Text(words.title)
                }
                .padding()
                .glassEffect()
                .accessibilityElement(children: .combine)
                .allowsHitTesting(false)
            } else {
                // The largest text sizes need more than a screen.
                ViewThatFits(in: .vertical) {
                    // A tap can wake the machine's display through the words.
                    page(cover, words).allowsHitTesting(cover.canRetry || canClose)
                    ScrollView { page(cover, words) }
                }
            }
        }
    }

    private func page(_ cover: ScreenModel.Cover, _ words: CoverWords) -> some View {
        ContentUnavailableView {
            Label {
                // Cut short, it would count as one that fits.
                Text(words.title).fixedSize(horizontal: false, vertical: true)
            } icon: {
                if let symbol = words.symbol { Image(systemName: symbol) }
            }
        } description: {
            if let detail = words.detail { Text(verbatim: detail) }
        } actions: {
            Group {
                if cover.canRetry {
                    Button("Try Again") { model.retry() }.buttonStyle(.glassProminent)
                } else if canClose {
                    Button("Close Window") { dismiss() }.buttonStyle(.glassProminent)
                }
            }
            .controlSize(.large)
        }
    }
}

// Something that just happened, over the picture for a few seconds, and spoken.
private struct ScreenNoticeView: View {
    let model: ScreenModel

    var body: some View {
        ZStack {
            if let notice = model.notice {
                Label {
                    Text(verbatim: notice.text)
                } icon: {
                    Image(systemName: notice.symbol)
                }
                .padding()
                .glassEffect()
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.default, value: model.notice)
        .task(id: model.notice) {
            guard let notice = model.notice else { return }
            AccessibilityNotification.Announcement(notice.text).post()
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            model.notice = nil
        }
    }
}
