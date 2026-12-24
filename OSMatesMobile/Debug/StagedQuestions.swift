#if DEBUG
    import Foundation
    import OSMatesMobileApplication
    import OSMatesMobileDemo
    import OSMatesMobileDomain
    import OSMatesMobilePresentation

    // Every state of a question, and of the notifications about them.
    extension StagedScene {
        var isAboutQuestions: Bool { rawValue.hasPrefix("question") }

        var asked: DemoMac.Example? {
            switch self {
            case .questionSharingMachine: .sharingMachine
            case .questionNewMachines: .newMachines
            case .questionFolder: .folder
            case .questionFile: .file
            case .questionDestination: .destination
            case .questionUSB: .usb
            case .questionDeleteMachine, .questionNoPasscode, .questionConfirming: .deleteMachine
            case .questionForwardPort: .forward
            case .questionLaterKind: .laterKind
            default: isAboutQuestions && !isOfTheList ? .machine : nil
            }
        }

        private var isOfTheList: Bool {
            switch self {
            case .questions, .questionsEmpty, .questionsNoMac, .questionsOffer, .questionsUnreachable,
                .questionsEarlier,
                .questionNotFound:
                true
            default: false
            }
        }

        var duration: Duration {
            switch self {
            case .questionExpired: .seconds(2)
            case .questionUnconfirmed, .questionTimeUp: .seconds(12)
            default: .seconds(600)
            }
        }

        // Before the app connects.
        func stageQuestions(_ mac: DemoMac) {
            if self == .questionsEmpty || self == .questionsOffer { mac.askNothing() }
            if self == .questionsEarlier {
                mac.end(mac.ask(.folder), as: .allowed, by: .thisDevice, lasting: .always)
                mac.end(mac.ask(.destination), as: .denied, by: .otherDevice)
                mac.end(mac.ask(.deleteMachine), as: .withdrawn, by: .mac)
            }
            if let asked { mac.ask(asked, lasting: duration) }
        }

        // MARK: - What the app is made of

        @MainActor func desk(_ library: MacLibrary, of mac: DemoMac?) -> QuestionDesk {
            QuestionDesk(
                library: library, signer: StagedSigner(real: mac?.signer, failure: signingFailure),
                cloud: StagedCloud(
                    current: cloud, neverSends: self == .questionSending,
                    refuses: self == .notificationsNotTurnedOn || self == .notificationsNotTurnedOff),
                store: DemoQuestionStore(
                    KeptQuestions(
                        wantsNotifications: wantsNotifications,
                        subscribedAccounts: self == .notificationsNotTurnedOff ? ["staged"] : [])),
                notices: StagedNotices(current: permission))
        }

        private var signingFailure: MacFailure? {
            guard self == .questionRefused else { return nil }
            return .refused(MacProblem(code: "notOffered", title: "This Mac doesn’t offer that anymore."))
        }

        private var wantsNotifications: Bool {
            [
                .notificationsOn, .notificationsMacProblem, .notificationsMacNotTold, .notificationsDenied,
                .notificationsNotTurnedOn, .questionSent, .questionUnconfirmed, .questionSending,
            ].contains(self)
        }

        private var cloud: CloudState {
            switch self {
            case .notificationsNoAccount: .noAccount
            case .notificationsRestricted: .restricted
            case .notificationsUnavailable, .questionNotSent: .unavailable
            case .questionsOffer, .questionSending, .questionSent, .questionUnconfirmed, .notificationsOn,
                .notificationsOff, .notificationsDenied, .notificationsMacProblem, .notificationsMacNotTold,
                .notificationsNotTurnedOn, .notificationsNotTurnedOff:
                .ready(account: "staged")
            default: .notInThisBuild
            }
        }

        private var permission: NotificationPermission {
            switch self {
            case .notificationsDenied: .denied
            case .notificationsOn, .notificationsMacProblem, .notificationsMacNotTold, .notificationsNotTurnedOn,
                .notificationsNotTurnedOff:
                .allowed
            default: .notAsked
            }
        }

        private struct StagedSigner: AnswerSigning {
            let real: (any AnswerSigning)?
            let failure: MacFailure?

            func question(token: String, of macs: [PairedMac]) -> AgentQuestion? {
                real?.question(token: token, of: macs)
            }

            func sign(
                _ answer: QuestionAnswer, to question: AgentQuestion, of mac: PairedMac, isConfirmed: Bool
            ) async throws(MacFailure) -> SentAnswer {
                guard let real, failure == nil else { throw failure ?? .unreachable }
                return try await real.sign(answer, to: question, of: mac, isConfirmed: isConfirmed)
            }
        }

        private struct StagedCloud: QuestionCloud {
            let current: CloudState
            let neverSends: Bool
            let refuses: Bool

            func state() -> CloudState { current }
            func subscribe() throws { if refuses { throw MacFailure.unreachable } }
            func unsubscribe() throws { if refuses { throw MacFailure.unreachable } }
            func questions(of macs: [PairedMac]) -> [AgentQuestion] { [] }
            func send(_ answer: SentAnswer) async throws {
                if neverSends { try await Task.sleep(for: .seconds(3600)) }
                guard case .ready = current else { throw MacFailure.unreachable }
            }
        }

        private actor StagedNotices: QuestionNotices {
            var current: NotificationPermission

            init(current: NotificationPermission) { self.current = current }

            func permission() -> NotificationPermission { current }
            func ask() -> Bool {
                if current == .notAsked { current = .allowed }
                return current == .allowed
            }
            func clear(_ questions: [AgentQuestion], of macID: String) {}
            func clearNews() {}
            func say(_ failure: LostAnswer, about question: AgentQuestion?, macName: String) {}
        }

        // MARK: - Where the window is

        @MainActor func openQuestions(_ navigation: Navigation, _ app: AppModel) async {
            func wait(_ isTrue: () -> Bool) async {
                while !isTrue(), (try? await Task.sleep(for: .milliseconds(50))) != nil {}
            }
            navigation.tab = .questions
            guard let asked else {
                if self == .questionNotFound {
                    await wait { app.library.macs.first?.isCurrent == true }
                    navigation.open(QuestionReference(macID: app.library.macs[0].id, questionID: "gone"))
                }
                return
            }
            await wait { app.library.questions.waiting.contains { $0.id == asked.id } }
            guard let question = app.library.questions.waiting.first(where: { $0.id == asked.id }) else { return }
            // Those that go on without the Mac, once its connection is lost.
            if isWithoutMac { await wait { app.library.macs.first?.state.failure != nil } }
            navigation.open(question.reference)
            try? await Task.sleep(for: .seconds(1))
            endQuestion(question.id)
        }

        private var isWithoutMac: Bool {
            [
                .questionSending, .questionSent, .questionUnconfirmed, .questionNotSent, .questionOffline,
                .questionTimeUp,
            ].contains(self)
        }

        @MainActor private func endQuestion(_ id: String) {
            guard let mac = Self.mac else { return }
            switch self {
            case .questionAllowedElsewhere: mac.end(id, as: .allowed, by: .otherDevice, lasting: .always)
            case .questionDeniedOnMac: mac.end(id, as: .denied, by: .mac)
            case .questionWithdrawn: mac.end(id, as: .withdrawn, by: .mac)
            case .questionReplaced: mac.end(id, as: .replaced, by: .mac)
            default: break
            }
        }

        // What the person taps on the page by itself.
        func answer(to question: AgentQuestion) -> QuestionAnswer? {
            switch self {
            case .questionAllowed, .questionSending, .questionSent, .questionUnconfirmed, .questionNotSent,
                .questionRefused:
                question.quickAllow.map(QuestionAnswer.allow)
            case .questionDenied: .deny
            case .questionNoPasscode, .questionConfirming: .allow(.once)
            default: nil
            }
        }
    }
#endif
