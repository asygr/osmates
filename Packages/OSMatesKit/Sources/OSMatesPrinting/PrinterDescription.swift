import OSMatesApplication
import OSMatesDomain

// What the printer says of itself (RFC 8011 5.4, PWG 5100.14's names where Windows reads them). It takes PDF alone, so it
// doesn't claim ipp-everywhere, which asks for PWG raster too.
enum PrinterDescription {
    static let name = "Mac Printer"
    static let uri = "ipp://\(GuestPrinterAddress.host):\(GuestPrinterAddress.port)\(GuestPrinterAddress.path)"
    static let format = "application/pdf"
    static let maximumCopies: Int32 = 99
    static let documentTimeout = Duration.seconds(60)
    private static let margin: Int32 = 423

    struct Medium: Hashable, Sendable {
        var name: String
        var width: Int32
        var height: Int32
    }

    static let media = [
        Medium(name: "iso_a4_210x297mm", width: 21000, height: 29700),
        Medium(name: "na_letter_8.5x11in", width: 21590, height: 27940),
        Medium(name: "iso_a3_297x420mm", width: 29700, height: 42000),
        Medium(name: "iso_a5_148x210mm", width: 14800, height: 21000),
        Medium(name: "na_legal_8.5x14in", width: 21590, height: 35560),
    ]
    static let sides = ["one-sided", "two-sided-long-edge", "two-sided-short-edge"]
    static let colorModes = ["auto", "color", "monochrome"]

    static let operations: [IPPOperation] = IPPOperation.allCases

    struct State: Sendable {
        var uptime: Int32
        var date: [UInt8]
        var queued: Int32
    }

    static func attributes(_ state: State) -> [IPPAttribute] {
        about(state) + requests + documents + jobs + paper
    }

    private static func about(_ state: State) -> [IPPAttribute] {
        [
            IPPAttribute("printer-uri-supported", .uri(uri)),
            IPPAttribute("uri-security-supported", .keyword("none")),
            IPPAttribute("uri-authentication-supported", .keyword("none")),
            IPPAttribute("printer-name", .name(name)),
            IPPAttribute("printer-info", .text(name)),
            IPPAttribute("printer-make-and-model", .text("OSMates Mac Printer")),
            IPPAttribute("printer-location", .text("")),
            IPPAttribute("printer-organization", .text("")),
            IPPAttribute("printer-organizational-unit", .text("")),
            IPPAttribute("printer-more-info", .uri("https://osmates.com/docs")),
            IPPAttribute("printer-uuid", .uri("urn:uuid:\(GuestPrinterAddress.uuid)")),
            IPPAttribute("printer-state", .enumeration(state.queued == 0 ? 3 : 4)),
            IPPAttribute("printer-state-reasons", .keyword("none")),
            IPPAttribute("printer-state-message", .text("")),
            IPPAttribute("printer-is-accepting-jobs", .boolean(true)),
            IPPAttribute("queued-job-count", .integer(state.queued)),
            IPPAttribute("printer-up-time", .integer(state.uptime)),
            IPPAttribute("printer-current-time", .dateTime(state.date)),
            IPPAttribute("color-supported", .boolean(true)),
            IPPAttribute("pages-per-minute", .integer(30)),
            IPPAttribute("pages-per-minute-color", .integer(30)),
        ]
    }

    private static let requests: [IPPAttribute] = [
        IPPAttribute("ipp-versions-supported", [.keyword("1.1"), .keyword("2.0")]),
        IPPAttribute("operations-supported", operations.map { .enumeration(Int32($0.rawValue)) }),
        IPPAttribute("charset-configured", .charset("utf-8")),
        IPPAttribute("charset-supported", .charset("utf-8")),
        IPPAttribute("natural-language-configured", .language("en")),
        IPPAttribute("generated-natural-language-supported", .language("en")),
        IPPAttribute("printer-get-attributes-supported", .keyword("document-format")),
        IPPAttribute("which-jobs-supported", [.keyword("completed"), .keyword("not-completed")]),
        IPPAttribute("job-ids-supported", .boolean(true)),
        IPPAttribute("preferred-attributes-supported", .boolean(false)),
    ]

    private static let documents: [IPPAttribute] = [
        IPPAttribute("document-format-default", .mimeType(format)),
        IPPAttribute("document-format-supported", .mimeType(format)),
        IPPAttribute("compression-supported", .keyword("none")),
        IPPAttribute("pdl-override-supported", .keyword("attempted")),
        IPPAttribute("multiple-document-jobs-supported", .boolean(false)),
        IPPAttribute("multiple-operation-time-out", .integer(Int32(documentTimeout.components.seconds))),
        IPPAttribute("multiple-operation-time-out-action", .keyword("abort-job")),
        IPPAttribute("job-k-octets-supported", .range(0...Int32(PrintLimits.document / 1024))),
    ]

    private static let jobs: [IPPAttribute] = [
        IPPAttribute(
            "job-creation-attributes-supported",
            PrintOptions.names.sorted().map { .keyword($0) }),
        IPPAttribute("copies-default", .integer(1)),
        IPPAttribute("copies-supported", .range(1...maximumCopies)),
        IPPAttribute("sides-default", .keyword(sides[0])),
        IPPAttribute("sides-supported", sides.map { .keyword($0) }),
        IPPAttribute("print-color-mode-default", .keyword("auto")),
        IPPAttribute("print-color-mode-supported", colorModes.map { .keyword($0) }),
        IPPAttribute("print-quality-default", .enumeration(4)),
        IPPAttribute("print-quality-supported", .enumeration(4)),
        IPPAttribute("printer-resolution-default", .resolution(600)),
        IPPAttribute("printer-resolution-supported", .resolution(600)),
        IPPAttribute("orientation-requested-default", .enumeration(3)),
        IPPAttribute("orientation-requested-supported", [.enumeration(3), .enumeration(4)]),
        IPPAttribute("finishings-default", .enumeration(3)),
        IPPAttribute("finishings-supported", .enumeration(3)),
        IPPAttribute("output-bin-default", .keyword("face-down")),
        IPPAttribute("output-bin-supported", .keyword("face-down")),
        IPPAttribute("page-ranges-supported", .boolean(false)),
    ]

    private static let paper: [IPPAttribute] = [
        IPPAttribute("media-default", .keyword(media[0].name)),
        IPPAttribute("media-supported", media.map { .keyword($0.name) }),
        IPPAttribute("media-ready", media.map { .keyword($0.name) }),
        IPPAttribute("media-size-supported", media.map { .collection(size($0)) }),
        IPPAttribute("media-col-default", .collection(collection(media[0]))),
        IPPAttribute("media-col-ready", media.map { .collection(collection($0)) }),
        IPPAttribute("media-col-database", media.map { .collection(collection($0)) }),
        IPPAttribute(
            "media-col-supported",
            [
                "media-bottom-margin", "media-left-margin", "media-right-margin", "media-size", "media-size-name",
                "media-source", "media-top-margin", "media-type",
            ].map { .keyword($0) }),
        IPPAttribute("media-source-supported", .keyword("auto")),
        IPPAttribute("media-type-supported", .keyword("stationery")),
        IPPAttribute("media-top-margin-supported", .integer(margin)),
        IPPAttribute("media-bottom-margin-supported", .integer(margin)),
        IPPAttribute("media-left-margin-supported", .integer(margin)),
        IPPAttribute("media-right-margin-supported", .integer(margin)),
    ]

    private static func size(_ medium: Medium) -> [IPPAttribute] {
        [
            IPPAttribute("x-dimension", .integer(medium.width)),
            IPPAttribute("y-dimension", .integer(medium.height)),
        ]
    }

    private static func collection(_ medium: Medium) -> [IPPAttribute] {
        [
            IPPAttribute("media-size", .collection(size(medium))),
            IPPAttribute("media-size-name", .keyword(medium.name)),
            IPPAttribute("media-top-margin", .integer(margin)),
            IPPAttribute("media-bottom-margin", .integer(margin)),
            IPPAttribute("media-left-margin", .integer(margin)),
            IPPAttribute("media-right-margin", .integer(margin)),
            IPPAttribute("media-source", .keyword("auto")),
            IPPAttribute("media-type", .keyword("stationery")),
        ]
    }
}
