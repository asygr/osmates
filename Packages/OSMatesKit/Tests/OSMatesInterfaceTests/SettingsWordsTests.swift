import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import OSMatesTesting
import Testing

@testable import OSMatesInterface

// The app's Settings in words (ADR-0126, ADR-0155, ADR-0164).
@Suite struct SettingsWordsTests {
    @Test func aGonePaneOpensGeneral() {
        #expect(SettingsPane(stored: "license") == .general)
        #expect(SettingsPane(stored: nil) == .general)
        #expect(SettingsPane(stored: "storage") == .storage)
        #expect(Set(SettingsPane.allCases.map(\.symbolName)).count == SettingsPane.allCases.count)
    }

    @Test func theServiceSaysItsNetworks() {
        #expect(!SettingsWords.networks([]).isEmpty)
        #expect(
            SettingsWords.networks([NetworkSpec(name: "lab", mode: .hostOnly), NetworkSpec(name: "default")])
                == "lab (host-only) and default (shared)")
    }

    // Numbers and days in the Mac's own format.
    @Test func aReportSaysWhatItIsAbout() throws {
        let tenths = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        #expect(SettingsWords.report(.crash(.daemon)) != SettingsWords.report(.crash(.virtualization)))
        #expect(SettingsWords.report(.hang(.app, milliseconds: 4200)).contains(4.2.formatted(tenths)))
        #expect(SettingsWords.report(.hang(.worker, milliseconds: 2000)).contains(2.0.formatted(tenths)))
        let day = try #require(ReportDay.interval("2026-11-02")).start
        var utc = Date.FormatStyle.dateTime.day().month(.wide).year()
        utc.timeZone = .gmt
        #expect(SettingsWords.report(.usage(day)).contains(day.formatted(utc)))
    }

    static let day = Date(timeIntervalSince1970: 1_800_000_000)
    static let standings: [Entitlement] = [
        .free(.builtFromSource), .beta, .free(.account),
        Entitlement(edition: .pro, basis: .account, features: Set(EditionFeature.allCases)),
        .free(.account, lapse: .ended(on: day)), .free(.account, lapse: .unconfirmed(since: day)),
        .free(.account, lapse: .releaseAfterUpdates(updatesThrough: day)),
        .free(.account, lapse: .releaseBetweenUpdates(ended: day, renewed: day.addingTimeInterval(20 * 86_400))),
        .free(.account, lapse: .releaseBeforeListedUpdates(from: day)), .free(.account, lapse: .unreadable),
        .free(.account, lapse: .macLimit(holders: ["Studio"])), .free(.account, lapse: .macLimit(holders: [])),
        .free(.account, lapse: .removedFromAccount(on: day)), .free(.account, lapse: .accountLocked),
        Entitlement(edition: .team, basis: .account, features: Set(EditionFeature.allCases)),
    ]

    static let held = AccountMac(
        id: FakeAccountService.otherMac.id, name: "Studio", lastSeen: day, licensedSince: day, offlineUntil: day)
    static let unplaced = AccountMac(id: FakeAccountService.otherMac.id, name: "Attic")

    @Test func eachStandingAndFeatureHasItsOwnWords() {
        let words = Self.standings.map { EditionWords.standing($0) }
        #expect(Set(words).count == Self.standings.count)
        #expect(Set(EditionFeature.allCases.map(EditionWords.feature)).count == EditionFeature.allCases.count)
    }

    // A control left out names the edition that adds it: Team's own features never say Pro.
    @Test func aFooterNamesTheEditionThatAddsTheFeature() {
        for feature in EditionFeature.allCases {
            let name = feature.edition == .team ? "OSMates Team" : "OSMates Pro"
            #expect(EditionWords.requires(feature).contains(name), "\(feature)")
        }
    }

    // Free signed out needs no account, signed in the account has no plan, and a Mac limit names its Macs.
    @Test func theStandingFollowsTheAccount() {
        #expect(
            EditionWords.standing(.free(.account)) != EditionWords.standing(.free(.account), signedIn: true))
        let full = EditionWords.standing(.free(.account, lapse: .macLimit(holders: ["Studio", "Attic"])))
        #expect(full.contains(["“Studio”", "“Attic”"].formatted(.list(type: .and))), "\(full)")
        // A lapse is the account's word whether or not this Mac is signed in.
        for entitlement in Self.standings where entitlement.lapse != nil {
            #expect(EditionWords.standing(entitlement) == EditionWords.standing(entitlement, signedIn: true))
        }
    }

    @Test func aReleaseOutsideTheYearsOfUpdatesSaysTheDay() {
        let lapses: [EditionLapse] = [
            .releaseAfterUpdates(updatesThrough: Self.day), .releaseBeforeListedUpdates(from: Self.day),
        ]
        for lapse in lapses {
            #expect(EditionWords.standing(.free(.account, lapse: lapse)).contains(EditionWords.day(Self.day)))
        }
    }

    // Pro bought before 1.0: its year starts with 1.0, and the betas before it run as Pro; no countdown (ADR-0222).
    @Test func proBeforeOnePointZeroSaysWhenItsYearStarts() throws {
        let waiting = Entitlement.pro(validThrough: Self.day, updatesFrom: "1.0.0")
        let release = try #require(waiting.updatesFromName)
        #expect(EditionWords.updatesFrom(release).contains("OSMates 1.0"))
        #expect(EditionWords.updatesFromDetail(release).contains("OSMates 1.0"))
        #expect(EditionWords.standing(waiting) == EditionWords.standing(.pro()))
    }

    // Who signed in and the teams whose seat gives Team, this Mac among the account's places, and each Mac's row.
    @Test func theAccountSaysWhoAndWhichMacs() throws {
        let day = EditionWords.day(Self.day)
        #expect(AccountWords.seats(in: ["Acme"]).contains("“Acme”"))
        #expect(AccountWords.seats(in: ["Acme", "Lab"]).contains(["“Acme”", "“Lab”"].formatted(.list(type: .and))))

        let status = FakeAccountService.signedIn
        let inUse = try #require(AccountWords.macsInUse(status))
        #expect(inUse.contains("2") && inUse.contains("3"))
        #expect(AccountWords.thisMac(status, heldUntil: nil) == nil)
        #expect(AccountWords.thisMac(status, heldUntil: Self.day)?.contains(day) == true)
        var placeless = status
        placeless.thisMac = nil
        #expect(AccountWords.thisMac(placeless, heldUntil: nil) != nil)
        placeless.macsInUse = nil
        #expect(AccountWords.macsInUse(placeless) == nil)

        let seen = EditionWords.day(Date(timeIntervalSince1970: 1_799_000_000))
        #expect(AccountWords.mac(FakeAccountService.otherMac, heldUntil: nil).contains(seen))
        #expect(AccountWords.mac(Self.held, heldUntil: Self.day).ranges(of: day).count == 2)
        #expect(!AccountWords.mac(Self.unplaced, heldUntil: nil).isEmpty)
        #expect(AccountWords.macsLead(limit: 3) != AccountWords.macsLead(limit: nil))
    }

    // Signed out on an activation file, the pane says until when, and that nothing confirms the file again.
    @Test func aSignedOutMacOnAnActivationFileSaysUntilWhen() {
        #expect(AccountWords.signedOut(activatedUntil: Self.day).contains(EditionWords.day(Self.day)))
        #expect(!AccountWords.signedOut(activatedUntil: nil).contains(EditionWords.day(Self.day)))
        #expect(AccountWords.confirmedThrough(activated: true) != AccountWords.confirmedThrough(activated: false))
    }

    // The account's host comes from the status the private package reports, never from these words.
    @Test func activatingWithoutInternetNamesTheAccountsHostWhenTheStatusHasIt() {
        let signedOut = FakeAccountService.signedOut
        var hostless = signedOut
        hostless.manageURL = nil
        for words in [AccountWords.activationSteps, AccountWords.copyMachineIDHelp] {
            #expect(words(signedOut).contains("account.example.com"))
            #expect(!words(hostless).contains("example.com") && words(nil) == words(hostless))
        }
        #expect(AccountWords.activateHelp(signedOut).contains("account.example.com"))
        #expect(!AccountWords.activateHelp(hostless).contains("example.com"))
    }

    // Whole lines of 16 digits, nothing added but the breaks, so the ID wraps nowhere else.
    @Test func theMachineIDShowsInLinesOfSixteen() {
        let lines = AccountWords.lines(of: FakeHostIdentity.sampleID).split(separator: "\n")
        #expect(lines.count == 4 && lines.allSatisfy { $0.count == 16 })
        #expect(lines.joined() == FakeHostIdentity.sampleID)
        #expect(AccountWords.lines(of: "abc") == "abc" && AccountWords.lines(of: "").isEmpty)
    }

    // Removing this Mac is a sign-out; another Mac signs out at its next check; a held Mac says until when.
    @Test func removingAMacSaysWhatHappensToIt() {
        let (this, other) = (FakeAccountService.thisMac, FakeAccountService.otherMac)
        for words in [AccountWords.removeQuestion, AccountWords.removeMessage] {
            #expect(words(other).contains("“Studio”") && !words(this).contains("“"))
        }
        #expect(AccountWords.remove(other).contains("“Studio”"))
        #expect(AccountWords.removeHelp(Self.held, heldUntil: Self.day).contains(EditionWords.day(Self.day)))
    }

    // Signing out keeps the plan an activation file holds; removing this Mac is off while it holds the place.
    @Test func signingOutSaysWhatThisMacKeeps() {
        let day = EditionWords.day(Self.day)
        let status = FakeAccountService.signedIn
        #expect(AccountWords.signOutQuestion(email: "ada@example.com").contains("ada@example.com"))
        #expect(!AccountWords.signOutQuestion(email: nil).isEmpty)
        #expect(
            AccountWords.signOut(heldUntil: Self.day).contains(day)
                && !AccountWords.signOut(heldUntil: nil).contains(day))
        let held = AccountWords.alsoRemove(status, heldUntil: Self.day)
        let free = AccountWords.alsoRemove(status, heldUntil: nil)
        var placeless = status
        placeless.thisMac = nil
        #expect(held.contains(day) && free != held && AccountWords.alsoRemove(placeless, heldUntil: nil) != free)
    }

    // One footer line per problem, with how long the last word holds when it does; a step's failure names the step.
    @Test func aProblemIsOneLineAndAFailureNamesItsStep() {
        let day = EditionWords.day(Self.day)
        let unreachable = AccountProblem.unreachable(since: Self.day)
        #expect(AccountWords.problem(unreachable, holdsUntil: Self.day).ranges(of: day).count == 2)
        #expect(AccountWords.problem(unreachable, holdsUntil: nil).ranges(of: day).count == 1)
        let problems: [AccountProblem] = [unreachable, .keychainUnavailable, .revokeFailed]
        #expect(Set(problems.map { AccountWords.problem($0, holdsUntil: nil) }).count == problems.count)
        let actions: [AccountModel.Failure.Action] = [.signIn, .signOut, .removeMac, .refresh, .importFile]
        #expect(Set(actions.map(AccountWords.failure)).count == actions.count)
    }
}
