import Foundation

// Where a sentence's words come from: English for logs, the audit trail, MCP, JSON and the command line, or the app's
// catalog in the language of the person who reads (ADR-0275).
public struct Wording: Sendable {
    // Finds the bundle this code is in, which has no catalog, so each lookup there gives the sentence in the code.
    private final class Marker {}

    // The POSIX locale never follows the Mac's region.
    public static let english = Wording(bundle: Bundle(for: Marker.self), locale: Locale(identifier: "en_US_POSIX"))

    private let bundle: Bundle
    public let locale: Locale

    public init(bundle: Bundle, locale: Locale) {
        self.bundle = bundle
        self.locale = locale
    }

    public func callAsFunction(_ sentence: String.LocalizationValue) -> String {
        text(sentence).description
    }

    // The guest's words stay pieces of their own, wherever a language puts them (ADR-0102).
    public func text(_ sentence: String.LocalizationValue) -> HostText {
        let looked = String(localized: sentence, bundle: bundle, locale: locale)
        return HostText(marked: isEnglish ? BidiIsolate.removed(from: looked) : looked)
    }

    // For a sentence that quotes the guest.
    public func guest(_ words: String) -> String {
        GuestMark.around(words)
    }
}

// Foundation puts these around an argument once one holds a right-to-left character. A person's text needs them; English
// for a program, an agent or a log keeps the name alone, and a guest's words are marked by the surface.
private enum BidiIsolate {
    static let first: Unicode.Scalar = "\u{2068}"
    static let last: Unicode.Scalar = "\u{2069}"

    static func removed(from sentence: String) -> String {
        var inGuest = false
        var kept = String.UnicodeScalarView()
        for scalar in sentence.unicodeScalars {
            if scalar == GuestMark.start { inGuest = true }
            if scalar == GuestMark.end { inGuest = false }
            if inGuest || (scalar != first && scalar != last) { kept.append(scalar) }
        }
        return String(kept)
    }
}

// Where the guest's words begin and end in a sentence while it is looked up: ASCII's start and end of text, which no
// sentence has. AttributedString(localized:) would read the sentence, names in it too, as Markdown.
private enum GuestMark {
    static let start: Unicode.Scalar = "\u{2}"
    static let end: Unicode.Scalar = "\u{3}"

    static func around(_ words: String) -> String {
        var marked = String.UnicodeScalarView([start])
        marked.append(contentsOf: words.unicodeScalars.lazy.filter { $0 != start && $0 != end })
        marked.append(end)
        return String(marked)
    }
}

extension HostText {
    fileprivate init(marked text: String) {
        self.init()
        for (index, part) in text.unicodeScalars.split(separator: GuestMark.start, omittingEmptySubsequences: false)
            .enumerated()
        {
            let pieces = part.split(separator: GuestMark.end, maxSplits: 1, omittingEmptySubsequences: false)
            guard index > 0, let guest = pieces.first else {
                append(.host(String(part)))
                continue
            }
            append(.guest(String(guest)))
            append(.host(pieces.dropFirst().map { String($0) }.joined()))
        }
    }

    // For a sentence that quotes this text.
    public var quoted: String {
        pieces.map { piece in
            switch piece {
            case .host(let text): text
            case .guest(let text): GuestMark.around(text)
            }
        }.joined()
    }
}

extension Wording {
    public func explanation(
        problem: String.LocalizationValue, suggestion: String.LocalizationValue? = nil, actions: [RecoveryAction] = [],
        kind: ProblemKind = .failed, detail: String? = nil
    ) -> Explanation {
        explanation(stating: text(problem), suggestion: suggestion, actions: actions, kind: kind, detail: detail)
    }

    // For a problem that is worded already.
    public func explanation(
        stating problem: HostText, suggestion: String.LocalizationValue? = nil, actions: [RecoveryAction] = [],
        kind: ProblemKind = .failed, detail: String? = nil
    ) -> Explanation {
        Explanation(
            problem: problem, suggestion: suggestion.map { callAsFunction($0) }, actions: actions, kind: kind,
            detail: detail)
    }

    func said(_ problem: String.LocalizationValue) -> Explanation {
        explanation(problem: problem)
    }

    func waits(_ problem: String.LocalizationValue, _ suggestion: String.LocalizationValue? = nil) -> Explanation {
        explanation(problem: problem, suggestion: suggestion, kind: .temporary)
    }
}

extension Wording {
    // As the Finder counts a file, unless the style is binary.
    public func fileSize(_ bytes: UInt64, style: ByteCountFormatStyle.Style = .file) -> String {
        bytes.formatted(.byteCount(style: style).locale(locale))
    }

    // As a person reads a wait: whole seconds from a second up, milliseconds below.
    public func duration(_ duration: Duration) -> String {
        let shown = duration >= .seconds(1) ? Duration.seconds(duration.components.seconds) : max(.zero, duration)
        return shown.formatted(
            .units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .wide, fractionalPart: .hide)
                .locale(locale))
    }

    public func list(_ names: [String]) -> String {
        names.formatted(.list(type: .and).locale(locale))
    }

    public func alternatives(_ names: [String]) -> String {
        names.formatted(.list(type: .or).locale(locale))
    }

    // English for a machine to read has 2026-12-23 in it, and a person their own calendar's form.
    public func day(_ date: Date) -> String {
        isEnglish
            ? date.formatted(.iso8601.year().month().day())
            : date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale))
    }

    // The same for a time, which a machine's log and an agent's session give in UTC.
    public func moment(_ date: Date) -> String {
        isEnglish
            ? date.formatted(.iso8601)
            : date.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: locale))
    }

    // On this Mac's clock, for a moment of today.
    public func time(_ date: Date) -> String {
        guard isEnglish else {
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
        }
        return date.formatted(
            Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    // Binary units, as disks and memory are given.
    public func binarySize(_ bytes: UInt64) -> String {
        let gibibytes = Double(bytes) / Double(1 << 30)
        guard gibibytes >= 1 else { return "\(bytes >> 20) MiB" }
        return gibibytes.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(locale)) + " GiB"
    }

    public func grouped(_ count: Int) -> String {
        count.formatted(.number.grouping(.automatic).locale(isEnglish ? Locale(identifier: "en_US") : locale))
    }

    private var isEnglish: Bool { locale == Self.english.locale }
}

// A cause worded in one place: its English is its description, and the app words it in the person's language.
public protocol Worded: CustomStringConvertible {
    func description(in words: Wording) -> String
}

extension Worded {
    public var description: String { description(in: .english) }
}
