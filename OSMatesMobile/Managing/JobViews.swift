import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI

// What the Mac says of the work: how much of it, or only that it goes on.
struct JobProgressView: View {
    let progress: JobProgress

    var body: some View {
        if let fraction = progress.fraction {
            ProgressView(value: fraction)
        } else {
            ProgressView().progressViewStyle(.linear)
        }
    }
}

// On a machine's page: what goes on with it, or how the last of it failed.
struct JobSection: View {
    let job: MacJob
    let machine: MachineSummary
    let macID: String
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions

    var body: some View {
        Section {
            if job.isRunning {
                VStack(alignment: .leading) {
                    Text(verbatim: job.status)
                    JobProgressView(progress: job.progress)
                    if let text = job.detail {
                        Text(verbatim: text)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)
                if job.canCancel {
                    Button("Stop") {
                        let request = ActionModel.Request(.cancelJob(job.id), on: macID, name: machine.name)
                        Task { await actions.perform(request) }
                    }
                    .disabled(app.library.isSending(to: job.id, on: macID))
                }
            } else {
                FailureLabel(title: job.failedTitle, problem: job.problem)
                Button("Dismiss") { app.library.seen(job) }
            }
        }
    }
}

struct FailureLabel: View {
    let title: String
    let problem: MacProblem?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(verbatim: title)
                if let problem {
                    Text(verbatim: problem.text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        }
    }
}

// A machine that isn't there yet. The Mac goes on with it while this app is closed.
struct CreationRow: View {
    let creation: Creation
    let macID: String
    @Environment(AppModel.self) private var app
    @Environment(ActionModel.self) private var actions

    private var isSending: Bool { app.library.isSending(to: creation.id, on: macID) }

    var body: some View {
        if creation.state == .stopped {
            FailureLabel(title: String(localized: "“\(creation.name)” Stopped"), problem: creation.problem)
            // A sidebar's list shows a button as plain text.
            Button("Try Again") {
                let request = ActionModel.Request(.resumeCreation(creation.id), on: macID, name: creation.name)
                Task { await actions.perform(request) }
            }
            .foregroundStyle(.tint)
            .disabled(isSending)
            Button("Remove…", role: .destructive) { actions.delete(creation, on: macID) }
                .disabled(isSending)
        } else {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: creation.name).font(.headline)
                    JobProgressView(progress: creation.progress)
                    Text(verbatim: creation.progress.step?.text ?? String(localized: "Preparing"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                Button {
                    actions.delete(creation, on: macID)
                } label: {
                    Label("Stop Creating…", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .imageScale(.large)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(isSending)
            }
            .swipeActions {
                Button("Stop Creating…", systemImage: "xmark", role: .destructive) {
                    actions.delete(creation, on: macID)
                }
            }
        }
    }
}
