import Foundation
import HTTPTypes

// The one range of bytes a Range field asks for (RFC 9110 section 14.2).
public enum ByteRange {
    // Nil means all of it: without a field, with one that isn't a single range of bytes, or when If-Range names
    // another version.
    public static func bytes(
        of field: String?, ifRange: String?, tag: String, size: UInt64
    ) throws -> Range<UInt64>? {
        if let ifRange, ifRange != tag { return nil }
        guard let match = field?.wholeMatch(of: /bytes=(\d*)-(\d*)/) else { return nil }
        let (first, last) = (UInt64(match.1), UInt64(match.2))
        // A number that is no UInt64 is past every end.
        if !match.1.isEmpty, first == nil { throw unsatisfiable(size) }
        switch (first, last) {
        case (nil, nil): return nil
        case (nil, let count?):
            guard count > 0, size > 0 else { throw unsatisfiable(size) }
            return (size - min(count, size))..<size
        case (let first?, let last):
            if let last, last < first { return nil }
            guard first < size else { throw unsatisfiable(size) }
            return first..<min(last ?? (size - 1), size - 1) + 1
        }
    }

    private static func unsatisfiable(_ size: UInt64) -> ProblemError {
        ProblemError(
            416, .invalidRequest, "The file ends before this range.", fields: [(.contentRange, "bytes */\(size)")])
    }
}
