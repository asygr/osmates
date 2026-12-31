import OSMatesDomain
import OSMatesPresentation
import SwiftUI
import UniformTypeIdentifiers

// The person's own agent over ACP: its messages, plans, tool calls and proposed changes, its questions as a sheet, and
// Stop for the running turn (ADR-0200). Nothing starts until the person clicks Start. The field to ask in floats over
// the conversation (ADR-0259).
public struct LocalAgentView: View {
    public static let idealSize = CGSize(width: 560, height: 720)
    public static let minimumSize = CGSize(width: 420, height: 420)

    @Bindable private var model: LocalAgentModel
    @State private var choosesFolder = false
    @State private var choosesProgram = false
    @FocusState private var promptFocused: Bool

    public init(model: LocalAgentModel) {
        self.model = model
    }

    private var agent: String {
        LocalAgentWords.agentName(model)
    }

    public var body: some View {
        Group {
            switch model.phase {
            case .idle:
                setup
            case .starting:
                ProgressView(String(localized: "Starting “\(agent)”…", bundle: .module))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready, .ended:
                transcript
                    .safeAreaBar(edge: .bottom) { footer }
            }
        }
        .frame(
            minWidth: Self.minimumSize.width, idealWidth: Self.idealSize.width, maxWidth: .infinity,
            minHeight: Self.minimumSize.height, idealHeight: Self.idealSize.height, maxHeight: .infinity
        )
        .plainToolbar()
        .toolbar { toolbar }
        .navigationTitle(LocalAgentWords.windowTitle(machine: model.machine?.name))
        .navigationSubtitle(model.title.map(LocalAgentWords.agentText) ?? "")
        .sheet(item: permissionBinding) { permission in
            LocalAgentPermissionView(permission: permission, agent: agent) { option in
                Task { await model.answer(permission, with: option) }
            }
        }
        .fileImporter(isPresented: $choosesProgram, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                model.choose(executable: url.path(percentEncoded: false))
            }
        }
        .task { await model.findPrograms() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.window")
    }

    private var permissionBinding: Binding<LocalAgentPermission?> {
        Binding(get: { model.permission }, set: { _ in })
    }

    // MARK: - Before the start

    @ViewBuilder private var setup: some View {
        if model.programs.isEmpty {
            MessagePage(
                symbol: "person.crop.circle.badge.questionmark",
                title: String(localized: "No Agent Found", bundle: .module),
                text: String(
                    localized:
                        "Install an agent that speaks the Agent Client Protocol, such as Claude Code’s ACP adapter or Codex’s, then look again.",
                    bundle: .module)
            ) {
                Button(String(localized: "Choose Program…", bundle: .module)) { choosesProgram = true }
                Button(String(localized: "Look Again", bundle: .module)) { Task { await model.findPrograms() } }
                    .buttonStyle(.glassProminent)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PageTitle(
                        title: String(localized: "Ask Your Own Agent", bundle: .module),
                        lead: String(
                            localized: "It runs as you, signed in its own way. OSMates gives it no key or password.",
                            bundle: .module))
                    choices
                    if let failure = model.failure {
                        failureLabel(failure)
                    }
                }
                .scenePadding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaBar(edge: .bottom) {
                ActionBar {
                    Button(
                        String(
                            localized: "agent.start", defaultValue: "Start", bundle: .module,
                            comment: "Starts the agent's program on this Mac")
                    ) { Task { await model.start() } }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStart)
                    .accessibilityIdentifier("agent.start")
                }
            }
        }
    }

    private var choices: some View {
        Form {
            Picker(String(localized: "Agent", bundle: .module), selection: $model.program) {
                ForEach(model.programs) { program in
                    Text(verbatim: program.name).tag(Optional(program))
                }
            }
            .accessibilityIdentifier("agent.program")
            if let program = model.program {
                path(([program.executable] + program.arguments).joined(separator: " "))
            }
            Button(String(localized: "Choose Program…", bundle: .module)) { choosesProgram = true }
            Picker(String(localized: "Tools", bundle: .module), selection: $model.profile) {
                ForEach(AgentProfile.ordered, id: \.self) { profile in
                    Text(verbatim: profile.title).tag(profile)
                }
            }
            .accessibilityIdentifier("agent.profile")
            FormDetail(model.profile.detail)
            LabeledContent(String(localized: "Folder", bundle: .module)) {
                Button(String(localized: "Choose Folder…", bundle: .module)) { choosesFolder = true }
            }
            path(model.folder)
            FormDetail(String(localized: "The agent works in this folder on your Mac.", bundle: .module))
        }
        .formStyle(.columns)
        .controlSize(.large)
        // On the form, as one view takes one file importer.
        .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                model.folder = url.path(percentEncoded: false)
            }
        }
    }

    private func path(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(idealWidth: 240, maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - The conversation

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if model.entries.isEmpty {
                        MessagePage(
                            symbol: "bubble.left.and.text.bubble.right",
                            title: String(localized: "Ask “\(agent)”", bundle: .module),
                            text: model.machine.map {
                                String(
                                    localized: "Your first request names “\($0.name)” to the agent.", bundle: .module)
                            }
                                ?? String(
                                    localized: "It drives your machines with the permissions you give it.",
                                    bundle: .module))
                    }
                    ForEach(model.entries) { entry in
                        LocalAgentEntryView(entry: entry, agent: agent)
                            .id(entry.id)
                    }
                }
                .scenePadding()
            }
            .onChange(of: model.entries.last) {
                if let last = model.entries.last {
                    reader.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
        .accessibilityIdentifier("agent.transcript")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .ended(let exit) = model.phase {
                quit(exit)
            } else {
                if let failure = model.failure {
                    failureLabel(failure)
                }
                composer
            }
        }
        .scenePadding()
        .onAppear { promptFocused = true }
    }

    @ViewBuilder private func quit(_ exit: LocalAgentExit) -> some View {
        Notice(
            warning: "exclamationmark.triangle.fill", text: LocalAgentWords.quit(agent: agent, exit: exit)
        ) {
            Button(String(localized: "Start Again", bundle: .module)) { Task { await model.start() } }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canStart)
        }
        if !exit.errors.isEmpty {
            ScrollView {
                Text(verbatim: LocalAgentWords.agentText(exit.errors))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            .accessibilityLabel(Text("What the agent wrote before it quit", bundle: .module))
        }
    }

    private var composer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField(String(localized: "Ask “\(agent)”", bundle: .module), text: $model.draft, axis: .vertical)
                    .lineLimit(1...8)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular.interactive(), in: .rect(corners: .concentric(minimum: 20), isUniform: true))
                    .focused($promptFocused)
                    .onSubmit { Task { await model.send() } }
                    .accessibilityIdentifier("agent.prompt")
                sendOrStop
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .controlSize(.extraLarge)
            }
        }
    }

    @ViewBuilder private var sendOrStop: some View {
        if model.isWorking {
            Button {
                Task { await model.stop() }
            } label: {
                Label(String(localized: "Stop", bundle: .module), systemImage: "stop.fill")
            }
            .buttonStyle(.glass)
            .keyboardShortcut(".", modifiers: .command)
            .help(String(localized: "Stop the agent’s work on this request", bundle: .module))
            .accessibilityIdentifier("agent.stop")
        } else {
            Button {
                Task { await model.send() }
            } label: {
                Label(String(localized: "Send", bundle: .module), systemImage: "arrow.up")
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!model.canSend)
            .help(String(localized: "Send the request", bundle: .module))
            .accessibilityIdentifier("agent.send")
        }
    }

    private func failureLabel(_ failure: LocalAgentFailure) -> some View {
        let words = LocalAgentWords.failure(failure, agent: agent)
        return Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: words.problem)
                    .fixedSize(horizontal: false, vertical: true)
                if let suggestion = words.suggestion {
                    Text(verbatim: suggestion)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent.failure")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if model.isConnected {
                Menu {
                    Button(String(localized: "New Conversation", bundle: .module)) {
                        Task { await model.newSession() }
                    }
                    .disabled(model.isWorking)
                    if model.canReopen {
                        Section(String(localized: "Earlier Conversations", bundle: .module)) {
                            if model.sessions.isEmpty {
                                Text("None in This Folder", bundle: .module)
                            }
                            ForEach(model.sessions) { session in
                                Button(sessionTitle(session)) { Task { await model.reopen(session) } }
                            }
                        }
                    }
                } label: {
                    Label(String(localized: "Conversations", bundle: .module), systemImage: "text.bubble")
                }
                .menuIndicator(.visible)
                .help(String(localized: "Start a new conversation or open an earlier one", bundle: .module))
                .accessibilityIdentifier("agent.conversations")
                Button {
                    Task { await model.end() }
                } label: {
                    Label(String(localized: "Quit Agent", bundle: .module), systemImage: "power")
                }
                .help(String(localized: "End the agent’s process", bundle: .module))
                .accessibilityIdentifier("agent.quit")
            }
        }
    }

    private func sessionTitle(_ session: LocalAgentSessionSummary) -> String {
        let title = session.title.map(LocalAgentWords.agentText) ?? String(localized: "Untitled", bundle: .module)
        guard let updated = session.updated else { return title }
        return String(
            localized: "agent.conversation.line",
            defaultValue: "\(title), \(updated.formatted(date: .abbreviated, time: .shortened))", bundle: .module,
            comment: "A conversation's title, then when it was last used")
    }
}

// One entry of the conversation.
struct LocalAgentEntryView: View {
    let entry: LocalAgentModel.Entry
    let agent: String

    var body: some View {
        switch entry.content {
        case .person(let text):
            Text(verbatim: LocalAgentWords.agentText(text))
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.tint.quaternary, in: .rect(corners: .concentric(minimum: 18), isUniform: true))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("You: \(LocalAgentWords.agentText(text))", bundle: .module))
        case .agent(let text, _):
            Text(LocalAgentWords.message(text))
                .textSelection(.enabled)
                .accessibilityLabel(
                    Text(
                        verbatim: String(
                            localized: "agent.message",
                            defaultValue: "\(agent): \(LocalAgentWords.agentText(text))", bundle: .module,
                            comment: "An agent's name, then what it wrote")))
        case .thought(let text, _):
            DisclosureGroup {
                Text(LocalAgentWords.message(text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Label(String(localized: "Thinking", bundle: .module), systemImage: "brain")
            }
        case .toolCall(let call):
            LocalAgentToolCallView(call: call)
        case .plan(let plan):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(plan.enumerated()), id: \.offset) { _, step in
                    Label {
                        Text(verbatim: LocalAgentWords.agentText(step.content))
                            .foregroundStyle(step.status == .pending ? .secondary : .primary)
                    } icon: {
                        Image(systemName: LocalAgentWords.planSymbol(step.status))
                            .foregroundStyle(step.status == .pending ? .secondary : .primary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(Text(verbatim: LocalAgentWords.agentText(step.content)))
                    .accessibilityValue(
                        Text(
                            verbatim:
                                "\(LocalAgentWords.planStatus(step.status)), \(LocalAgentWords.priority(step.priority))"
                        ))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Plan", bundle: .module))
        case .stopped(let reason):
            Label(LocalAgentWords.stopReason(reason), systemImage: "stop.circle")
        case .failure(let failure):
            let words = LocalAgentWords.failure(failure, agent: agent)
            Label {
                Text(verbatim: [words.problem, words.suggestion].compactMap { $0 }.joined(separator: " "))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }
        }
    }
}

// A tool call with its status, and what it changed or said under a disclosure.
struct LocalAgentToolCallView: View {
    let call: LocalAgentToolCall
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            LocalAgentCallDetails(
                content: call.content, locations: call.locations, input: call.input)
        } label: {
            HStack {
                Label {
                    Text(verbatim: LocalAgentWords.agentText(call.title))
                } icon: {
                    Image(systemName: LocalAgentWords.kindSymbol(call.kind))
                }
                Spacer()
                Image(systemName: LocalAgentWords.statusSymbol(call.status))
                    .symbolRenderingMode(call.status == .failed ? .multicolor : .monochrome)
                    .foregroundStyle(call.status == .failed ? .primary : .secondary)
                    .help(LocalAgentWords.status(call.status))
                    .accessibilityLabel(Text(verbatim: LocalAgentWords.status(call.status)))
            }
            .accessibilityElement(children: .combine)
        }
        .onAppear {
            isExpanded = call.content.contains { if case .diff = $0 { true } else { false } }
        }
    }
}

// What a call carries: the paths it touches, its input and its content, all read-only.
struct LocalAgentCallDetails: View {
    let content: [LocalAgentToolCall.Content]
    let locations: [LocalAgentToolCall.Location]
    let input: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(locations.enumerated()), id: \.offset) { _, location in
                Text(verbatim: path(location))
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            }
            if let input, !input.isEmpty {
                Text(verbatim: LocalAgentWords.agentText(input))
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHint(Text("Input", bundle: .module))
            }
            ForEach(Array(content.enumerated()), id: \.offset) { _, item in
                switch item {
                case .text(let text):
                    Text(LocalAgentWords.message(text))
                        .textSelection(.enabled)
                case .diff(let diff):
                    LocalAgentDiffView(diff: diff)
                case .terminal:
                    Text("The command’s output shows in the agent’s own terminal.", bundle: .module)
                case .link(let name, let uri):
                    Text(verbatim: "\(LocalAgentWords.agentText(name)) (\(LocalAgentWords.agentText(uri)))")
                        .textSelection(.enabled)
                case .other:
                    Text("Content the panel doesn’t show.", bundle: .module)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func path(_ location: LocalAgentToolCall.Location) -> String {
        let path = LocalAgentWords.agentText(location.path)
        guard let line = location.line else { return path }
        return "\(path):\(line)"
    }
}

// A proposed change as lines with a mark each: no color tells what changed.
struct LocalAgentDiffView: View {
    let diff: LocalAgentDiff

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(
                verbatim: diff.oldText == nil
                    ? String(localized: "New file \(LocalAgentWords.agentText(diff.path))", bundle: .module)
                    : LocalAgentWords.agentText(diff.path)
            )
            .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(diff.lines.enumerated()), id: \.offset) { _, line in
                    row(line)
                }
                if diff.isCut {
                    Text("Only the first \(LocalAgentDiff.maximumLines) lines are shown.", bundle: .module)
                        .padding(.top, 4)
                }
            }
            .font(.body.monospaced())
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ line: LocalAgentDiff.Line) -> some View {
        switch line.kind {
        case .unchanged:
            Text(verbatim: "  " + LocalAgentWords.agentText(line.text))
        case .removed:
            Text(verbatim: "- " + LocalAgentWords.agentText(line.text))
                .accessibilityLabel(Text("Removed: \(LocalAgentWords.agentText(line.text))", bundle: .module))
        case .added:
            Text(verbatim: "+ " + LocalAgentWords.agentText(line.text))
                .accessibilityLabel(Text("Added: \(LocalAgentWords.agentText(line.text))", bundle: .module))
        case .skipped(let count):
            Text("\(count) unchanged lines", bundle: .module)
                .padding(.vertical, 2)
        }
    }
}

// The agent's question before one of its own tool calls, in OSMates' words: what it is and what it touches, the
// agent's title as its own, and its choices by their kind. Escape refuses; nothing takes Return.
struct LocalAgentPermissionView: View {
    let permission: LocalAgentPermission
    let agent: String
    let answer: (LocalAgentPermission.Option?) -> Void

    var body: some View {
        SheetPage(width: SheetWidth.narrow) {
            PageTitle(
                title: LocalAgentWords.question(agent: agent, kind: permission.toolCall.kind), font: .title2)
            if let title = permission.toolCall.title, !title.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The agent says", bundle: .module)
                        .foregroundStyle(.secondary)
                    Text(verbatim: LocalAgentWords.agentText(title))
                        .textSelection(.enabled)
                }
            }
            LocalAgentCallDetails(
                content: permission.toolCall.content ?? [], locations: permission.toolCall.locations ?? [],
                input: permission.toolCall.input)
            VStack(alignment: .leading, spacing: 6) {
                Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 4) {
                    ForEach(permission.options) { option in
                        GridRow {
                            Text(verbatim: LocalAgentWords.option(option.kind))
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(verbatim: LocalAgentWords.agentText(option.name))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text("The agent keeps what Always and Never mean, and for how long.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            ForEach(permission.options) { option in
                button(for: option)
            }
            if permission.refusal == nil {
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) { answer(nil) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .onExitCommand { answer(permission.refusal) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.question")
    }

    @ViewBuilder private func button(for option: LocalAgentPermission.Option) -> some View {
        let words = LocalAgentWords.option(option.kind)
        Group {
            if option.id == permission.refusal?.id, !option.kind.allows {
                Button(words, role: .cancel) { answer(option) }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(words) { answer(option) }
            }
        }
        .accessibilityIdentifier("agent.question.\(option.kind.rawValue)")
    }
}
