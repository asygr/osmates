#if DEBUG
    import Foundation
    import OSMatesMobileApplication
    import OSMatesMobileClient
    import OSMatesMobileDemo
    import OSMatesMobileDevice
    import OSMatesMobileDomain
    import OSMatesMobilePresentation
    import OSMatesMobileQuestions

    // A state that is hard to reach, for looking at it and for the UI tests: `-scene stale` as a launch argument.
    enum StagedWatchScene: String, CaseIterable {
        case empty, demo, list, noMachines, noQuestions, connecting, stale, unreachable, removed, updateMac, keysLocked
        case questionQuick, questionNeedsPhone, questionFile, questionOther, questionNotFound, questionNotSent,
            questionAllowed, questionDenied, questionWithdrawn

        static let current: StagedWatchScene? = {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-scene"), arguments.indices.contains(index + 1) else {
                return nil
            }
            return StagedWatchScene(rawValue: arguments[index + 1])
        }()

        private var asked: DemoMac.Example? {
            switch self {
            case .questionQuick, .questionNotSent, .questionAllowed, .questionDenied, .questionWithdrawn: .machine
            case .questionNeedsPhone: .deleteMachine
            case .questionFile: .file
            case .questionOther: .laterKind
            default: nil
            }
        }

        @MainActor private static var mac: DemoMac?

        @MainActor func model(agent: UserAgent) -> WatchAppModel {
            WatchAppModel(
                desk: desk(agent), phone: NoPhone(), glances: nil,
                introduce: { () async throws(KeyFailure) in
                    if self == .keysLocked { throw .locked }
                    return WatchIntroduction(
                        id: "staged", name: "Apple Watch", tlsKey: Data(), answerKey: Data(), sealingKey: Data())
                },
                makeDemo: { try WatchComposition.demo(agent: agent) })
        }

        @MainActor private func desk(_ agent: UserAgent) -> QuestionDesk {
            guard self != .empty, self != .demo, self != .keysLocked,
                let mac = try? DemoMac(
                    name: "Mac Studio", agent: agent, pace: .milliseconds(5), confirm: WatchComposition.refuse)
            else {
                return QuestionDesk(
                    library: MacLibrary(
                        store: DemoStore([]), connector: Refusing(failure: .unreachable), paths: NoPaths()),
                    signer: NoSigner(), cloud: NoCloud(), store: DemoQuestionStore(), notices: NoNotices())
            }
            Self.mac = mac
            if self == .noMachines { mac.empty() }
            if self == .noQuestions || self == .noMachines { mac.askNothing() }
            if let asked { mac.ask(asked) }
            return QuestionDesk(
                library: MacLibrary(store: DemoStore([mac.paired]), connector: connector(mac), paths: NoPaths()),
                signer: mac.signer, cloud: NoCloud(), store: DemoQuestionStore(), notices: NoNotices())
        }

        private func connector(_ mac: DemoMac) -> any MacConnecting {
            switch self {
            case .connecting: Refusing(failure: nil)
            case .unreachable: Refusing(failure: .unreachable)
            case .removed: Refusing(failure: .removed)
            case .updateMac: Refusing(failure: .macTooOld)
            case .stale, .questionNotSent: Dropping(mac: mac)
            default: mac
            }
        }

        @MainActor func path(in app: WatchAppModel) async -> [QuestionReference] {
            func wait(_ isTrue: () -> Bool) async {
                while !isTrue(), (try? await Task.sleep(for: .milliseconds(50))) != nil {}
            }
            if self == .demo { app.startDemo() }
            guard rawValue.hasPrefix("question"), let mac = Self.mac else { return [] }
            guard let asked else { return [QuestionReference(macID: mac.paired.id, questionID: "gone")] }
            await wait { app.library.questions.waiting.contains { $0.id == asked.id } }
            guard let question = app.library.questions.waiting.first(where: { $0.id == asked.id }) else { return [] }
            if self == .questionNotSent { await wait { app.library.macs.first?.state.failure != nil } }
            Task {
                try? await Task.sleep(for: .seconds(1))
                switch self {
                case .questionAllowed, .questionNotSent:
                    if let allow = question.quickAllow {
                        await app.library.questions.answer(.allow(allow), to: question, reason: "")
                    }
                case .questionDenied: await app.library.questions.answer(.deny, to: question, reason: "")
                case .questionWithdrawn: mac.end(asked.id, as: .withdrawn, by: .mac)
                default: break
                }
            }
            return [question.reference]
        }

        private struct NoPhone: PhoneLinking {
            func introduce(_ watch: WatchIntroduction) async throws {}
            func macs() -> AsyncStream<WatchMacs> { AsyncStream { $0.finish() } }
        }

        private struct NoSigner: AnswerSigning {
            func question(token: String, of macs: [PairedMac]) -> AgentQuestion? { nil }
            func sign(
                _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, isConfirmed: Bool
            ) async throws(MacFailure) -> SentAnswer { throw .unreachable }
        }

        // Nil never answers.
        private struct Refusing: MacConnecting {
            let failure: MacFailure?

            func connect(to mac: PairedMac) async throws(MacFailure) -> MacConnection {
                if failure == nil { try? await Task.sleep(for: .seconds(3600)) }
                throw failure ?? .unreachable
            }
        }

        // Until the questions were read.
        private struct Dropping: MacConnecting {
            let mac: DemoMac

            func connect(to paired: PairedMac) async throws(MacFailure) -> MacConnection {
                guard !mac.wasAsked(for: "/questions") else { throw .unreachable }
                Task { [mac] in
                    while !mac.wasAsked(for: "/questions") { try? await Task.sleep(for: .milliseconds(50)) }
                    try? await Task.sleep(for: .seconds(1))
                    mac.mac.api.events.cut()
                }
                return try await mac.connect(to: paired)
            }
        }
    }
#endif
