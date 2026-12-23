import OSMatesDomain
import OSMatesInterface
import OSMatesPresentation
import SwiftUI

// An iPhone or iPad that asks for this Mac while Settings isn't adding one, in a window of its own so the library stays
// usable. Closing it answers nothing, and it closes itself once nothing asks and no answer failed.
struct DeviceQuestionWindow: View {
    static let id = "device-question"

    @Environment(PairedDevicesModel.self) private var devices
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let question = devices.question {
                DeviceQuestionView(question, failure: devices.problem(with: question)) { allow in
                    await devices.answer(question, allow: allow)
                }
                .id(question.id)
                .navigationTitle(DeviceQuestionView.title(of: question))
            } else if let failure = devices.answerFailure {
                ContentUnavailableView(
                    String(localized: "No device is asking"), systemImage: "exclamationmark.triangle",
                    description: Text(verbatim: Explanation(failure.error).problem.description))
            } else {
                ContentUnavailableView(String(localized: "No device is asking"), systemImage: "checkmark.circle")
            }
        }
        .onChange(of: devices.question == nil && devices.answerFailure == nil, initial: true) { _, isOver in
            if isOver { dismissWindow(id: Self.id) }
        }
        .onDisappear { devices.forgetAnswerFailure() }
    }
}
