import CoreMedia
import Foundation

public enum VideoCodec: String, CaseIterable, Sendable {
    case h264, hevc

    // From the RFC 6381 name in a configuration.
    public init?(name: String) {
        switch name.prefix(5) {
        case "avc1.": self = .h264
        case "hvc1.": self = .hevc
        default: return nil
        }
    }

    public var type: CMVideoCodecType { self == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC }
    // The record's box in ISO/IEC 14496-15.
    public var atom: String { self == .h264 ? "avcC" : "hvcC" }
    public var flag: VideoCodecs { self == .h264 ? .h264 : .hevc }
}

public struct VideoCodecs: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    // Bits without a codec are ignored.
    public init(rawValue: UInt8) { self.rawValue = rawValue & 0b11 }
    public static let h264 = VideoCodecs(rawValue: 1)
    public static let hevc = VideoCodecs(rawValue: 2)
}

public struct VideoConfiguration: Hashable, Sendable {
    public var display: UInt8
    public var configuration: UInt8
    public var width: UInt16
    public var height: UInt16
    // RFC 6381, as WebCodecs takes it: avc1.640033, hvc1.1.6.L153.B0.
    public var codec: String
    // The avcC or hvcC record.
    public var record: Data

    public init(display: UInt8, configuration: UInt8, width: UInt16, height: UInt16, codec: String, record: Data) {
        (self.display, self.configuration, self.width, self.height) = (display, configuration, width, height)
        (self.codec, self.record) = (codec, record)
    }
}

public struct VideoFrame: Hashable, Sendable {
    public var display: UInt8
    public var configuration: UInt8
    public var isKey: Bool
    public var sequence: UInt32
    public var microseconds: UInt64
    // NAL units, each behind its length as the record says.
    public var data: Data

    public init(
        display: UInt8, configuration: UInt8, isKey: Bool, sequence: UInt32, microseconds: UInt64, data: Data
    ) {
        (self.display, self.configuration, self.isKey) = (display, configuration, isKey)
        (self.sequence, self.microseconds, self.data) = (sequence, microseconds, data)
    }
}
