import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

extension ActionModel {
    convenience init(_ app: AppModel, isForOneOrder: Bool = false) {
        self.init(app: app, isForOneOrder: isForOneOrder) { $0.reason }
    }
}

extension View {
    // Everything an ActionModel has to ask or say, over the window or the sheet it belongs to.
    func orders(_ model: ActionModel, done: @escaping (OrderAnswer) -> Void = { _ in }) -> some View {
        modifier(OrderAlerts(model: model, done: done))
    }
}

private struct OrderAlerts: ViewModifier {
    @Bindable var model: ActionModel
    let done: (OrderAnswer) -> Void
    @Environment(AppModel.self) private var app
    @State private var allowing: AllowAgainModel?

    private var isAsking: Binding<Bool> {
        Binding {
            model.question != nil
        } set: {
            if !$0 { model.question = nil }
        }
    }
    private var isRefused: Binding<Bool> {
        Binding {
            model.refusal != nil
        } set: {
            if !$0 { model.refusal = nil }
        }
    }
    private var lacksPasscode: Binding<Bool> {
        Binding {
            model.help == .noPasscode
        } set: {
            if !$0 { model.help = nil }
        }
    }

    func body(content: Content) -> some View {
        content
            .alert(model.question?.title ?? "", isPresented: isAsking, presenting: model.question) { question in
                Button(question.button, role: question.role) { perform(question.request) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: $0.message)
            }
            .alert(
                model.refusal?.request.failedTitle ?? "", isPresented: isRefused, presenting: model.refusal
            ) { refusal in
                if refusal.failure.isWithoutAnswer {
                    Button("Try Again") { perform(refusal.request) }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK") {}
                }
            } message: { refusal in
                let text = refusal.failure.text(mac: app.library.mac(refusal.request.macID)?.mac.name ?? "")
                if refusal.failure.isWithoutAnswer {
                    Text("\(text) Trying again doesn’t do it twice.")
                } else {
                    Text(verbatim: text)
                }
            }
            .alert("Set a Passcode", isPresented: lacksPasscode) {
                Button("OK") {}
            } message: {
                Text(
                    "Your Mac asks who is there before this. Turn on a passcode in Settings on this \(Device.name), then try again."
                )
            }
            .onChange(of: model.help) {
                guard case .allowAgain(let macID) = model.help else { return }
                model.help = nil
                allowing = app.allowAgain(macID)
            }
            .sheet(item: $allowing) { AllowAgainView(model: $0) }
    }

    private func perform(_ request: ActionModel.Request) {
        Task {
            if let answer = await model.perform(request) { done(answer) }
        }
    }
}

// After the passcode was turned off and on, the Mac doesn't know this device's new key.
private struct AllowAgainView: View {
    let model: AllowAgainModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .asking:
                    ContentUnavailableView {
                        Label("Allow This \(Device.name) on Your Mac", systemImage: "desktopcomputer")
                    } description: {
                        Text(
                            "Its passcode changed since you added “\(model.mac.name)”. Click Allow on the Mac, so that this \(Device.name) can confirm again."
                        )
                    } actions: {
                        ProgressView()
                    }
                case .allowed:
                    ContentUnavailableView {
                        Label("This \(Device.name) Can Confirm", systemImage: "checkmark.circle")
                    } description: {
                        Text("Do again what you wanted to do.")
                    }
                case .failed(let failure):
                    ContentUnavailableView {
                        Label("Your Mac Didn’t Allow It", systemImage: "xmark.circle")
                    } description: {
                        Text(verbatim: failure.againText(mac: model.mac.name))
                    } actions: {
                        Group {
                            if failure != .busy, failure != .refused {
                                Button("Try Again") { Task { await model.ask() } }
                            }
                        }
                        .pageActions()
                    }
                }
            }
            .toolbar {
                if model.phase == .allowed {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", role: .confirm) { dismiss() }.keyboardShortcut(.defaultAction)
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark", role: .cancel) {
                            Task { await model.cancel() }
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .halfHighSheet()
        .task { await model.ask() }
    }
}

extension PairingFailure {
    fileprivate func againText(mac: String) -> String {
        switch self {
        case .refused: String(localized: "It was refused on “\(mac)”. You can ask again in 10 minutes.")
        case .busy: String(localized: "“\(mac)” takes no more requests now. Try again in 10 minutes.")
        case .expired: String(localized: "Nobody answered on “\(mac)”.")
        default: String(localized: "“\(mac)” can’t be reached.")
        }
    }
}
