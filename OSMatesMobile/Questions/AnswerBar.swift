import OSMatesMobileDevice
import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// Both answers weigh the same: neither is the suggested one.
struct AnswerBar: View {
    let model: QuestionModel
    let macName: String
    let answer: (QuestionAnswer) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    private var sending: QuestionAnswer? {
        if case .sending(let answer) = model.status { answer } else { nil }
    }

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        VStack {
            // The largest text sizes leave no room for it here, so there the page has it.
            if let failure = model.shownFailure, !typeSize.isAccessibilitySize {
                AnswerFailureLabel(failure: failure, macName: macName).font(.subheadline)
            }
            GlassEffectContainer {
                layout {
                    button(model.question.denyText, .deny, isSending: sending?.isAllowed == false)
                    if model.question.canBeAllowedHere {
                        button(
                            model.question.allowText, .allow(model.duration), isSending: sending?.isAllowed == true)
                    }
                }
            }
            .disabled(sending != nil)
            if model.question.canBeAllowedHere, model.needsConfirmation, let proof = DeviceOwner.proof {
                Text(verbatim: proof.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 500)
        .padding()
    }

    private func button(_ title: String, _ given: QuestionAnswer, isSending: Bool) -> some View {
        let deletes = model.question.isDeletion && given.isAllowed
        return Button(role: deletes ? .destructive : nil) {
            answer(given)
        } label: {
            // Glass doesn't draw the role.
            Text(verbatim: title)
                .foregroundStyle(deletes ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .opacity(isSending ? 0 : 1)
                .overlay { if isSending { ProgressView() } }
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityLabel(isSending ? Text("Sending your answer…") : Text(verbatim: title))
    }
}

struct AnswerFailureLabel: View {
    let failure: AnswerFailure
    let macName: String

    var body: some View {
        Label {
            Text(verbatim: failure.text(mac: macName))
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
    }
}

extension QuestionModel {
    // Without a passcode there is an alert that helps.
    var shownFailure: AnswerFailure? { failure == .refused(.cannotConfirm) ? nil : failure }
}

extension DeviceOwner.Proof {
    // What comes after a tap on Allow or Delete.
    var text: String {
        switch self {
        case .faceID: String(localized: "You confirm with Face ID.")
        case .touchID: String(localized: "You confirm with Touch ID.")
        case .opticID: String(localized: "You confirm with Optic ID.")
        case .passcode: String(localized: "You confirm with your passcode.")
        }
    }
}
