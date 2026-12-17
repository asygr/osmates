import Foundation

// Associated data as ADR-0260 point 14 writes it: each field after its length, a 32-bit big-endian number.
public enum AssociatedData {
    public static func joined(_ fields: [Data]) -> Data {
        var data = Data()
        for field in fields {
            withUnsafeBytes(of: UInt32(field.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(field)
        }
        return data
    }
}
