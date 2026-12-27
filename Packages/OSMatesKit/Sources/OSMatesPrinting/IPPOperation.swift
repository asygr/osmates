// The operations a printer has to have (RFC 8011 4.2.1), and those of PWG 5100.14 that Windows' driver uses.
enum IPPOperation: UInt16, CaseIterable, Sendable {
    case printJob = 0x0002
    case validateJob = 0x0004
    case createJob = 0x0005
    case sendDocument = 0x0006
    case cancelJob = 0x0008
    case getJobAttributes = 0x0009
    case getJobs = 0x000A
    case getPrinterAttributes = 0x000B
    case cancelMyJobs = 0x0039
    case closeJob = 0x003B

    var carriesDocument: Bool { self == .printJob || self == .sendDocument }
    var isAboutOneJob: Bool {
        switch self {
        case .sendDocument, .cancelJob, .getJobAttributes, .closeJob: true
        default: false
        }
    }
}

// RFC 8011 appendix B.
enum IPPStatus: UInt16, Error, Sendable {
    case ok = 0x0000
    case okIgnored = 0x0001
    case badRequest = 0x0400
    case notPossible = 0x0404
    case notFound = 0x0406
    case tooLarge = 0x0408
    case formatNotSupported = 0x040A
    case notSupportedHere = 0x040B
    case charsetNotSupported = 0x040D
    case compressionNotSupported = 0x040F
    case documentFormatError = 0x0411
    case internalError = 0x0500
    case operationNotSupported = 0x0501
    case versionNotSupported = 0x0503
    case busy = 0x0507
    case multipleDocumentsNotSupported = 0x0509
}
