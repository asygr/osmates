extension Unicode.Scalar {
    var isPrintable: Bool {
        switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: false
        default: true
        }
    }
}

extension String {
    // Without the characters that reorder, hide or break a line, for words another computer sent.
    var printable: String { String(String.UnicodeScalarView(unicodeScalars.filter(\.isPrintable))) }
}
