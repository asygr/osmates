import Foundation
import OSMatesDomain

// What a camera behind virtio-media says in Linux's V4L2, whose structures cross the queue in their 64-bit layout
// (linux/videodev2.h). A payload is the bytes of one structure, little-endian.
struct V4L2Payload: Equatable, Sendable {
    var bytes: [UInt8]

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    init(size: Int) {
        bytes = [UInt8](repeating: 0, count: size)
    }

    // Zero past the end.
    subscript(offset: Int) -> UInt32 {
        get {
            (0..<4).reduce(0) { value, index in
                offset + index < bytes.count ? value | UInt32(bytes[offset + index]) << (8 * UInt32(index)) : value
            }
        }
        set {
            for index in 0..<4 where offset + index < bytes.count {
                bytes[offset + index] = UInt8(truncatingIfNeeded: newValue >> (8 * UInt32(index)))
            }
        }
    }

    mutating func set(_ value: Int, at offset: Int) {
        self[offset] = UInt32(truncatingIfNeeded: value)
    }

    // NUL-terminated in its field.
    mutating func set(_ text: String, at offset: Int, size: Int) {
        for (index, byte) in text.utf8.prefix(size - 1).enumerated() where offset + index < bytes.count {
            bytes[offset + index] = byte
        }
    }
}

// Linux's error numbers, which are not all macOS's.
enum LinuxError: UInt32, Error {
    case busy = 16
    case invalid = 22
    case tooManyFiles = 24
    case accessDenied = 13
    case unknownRequest = 25
}

enum V4L2 {
    // The number of an ioctl's code, and its structure's size.
    enum Request: UInt32, CaseIterable {
        case enumerateFormats = 2
        case getFormat = 4
        case setFormat = 5
        case requestBuffers = 8
        case queryBuffer = 9
        case queueBuffer = 15
        case streamOn = 18
        case streamOff = 19
        case getParameters = 21
        case setParameters = 22
        case enumerateInputs = 26
        case getControl = 27
        case setControl = 28
        case queryControl = 36
        case getInput = 38
        case setInput = 39
        case tryFormat = 64
        case getControls = 71
        case setControls = 72
        case tryControls = 73
        case enumerateFrameSizes = 74
        case enumerateFrameIntervals = 75
        case queryExtendedControl = 103

        var size: Int {
            switch self {
            case .enumerateFormats: 64
            case .getFormat, .setFormat, .tryFormat: 208
            case .requestBuffers: 20
            case .queryBuffer, .queueBuffer: V4L2.bufferSize
            case .streamOn, .streamOff, .getInput, .setInput: 4
            case .getParameters, .setParameters: 204
            case .enumerateInputs: 80
            case .getControl, .setControl: 8
            case .queryControl: 68
            case .getControls, .setControls, .tryControls: 32
            case .enumerateFrameSizes: 44
            case .enumerateFrameIntervals: 52
            case .queryExtendedControl: 232
            }
        }

        // STREAMON and STREAMOFF only write to the device.
        var answers: Bool { self != .streamOn && self != .streamOff }
    }

    // V4L2_CAP_VIDEO_CAPTURE, V4L2_CAP_EXT_PIX_FORMAT and V4L2_CAP_STREAMING.
    static let capabilities: UInt32 = 0x1 | 0x20_0000 | 0x400_0000
    // V4L2_BUF_TYPE_VIDEO_CAPTURE and V4L2_MEMORY_MMAP.
    static let capture: UInt32 = 1
    static let mapped: UInt32 = 1
    static let motionJPEG = UInt32(littleEndian: 0x4750_4A4D)
    static let bufferSize = 88
    static let planeSize = 64
    static let mostPlanes = 8

    // The USB camera's sizes and rates (ADR-0198) that Android's camera service keeps, in Motion JPEG, as it takes no
    // YUY2. It asks for each size and rate twice while the rest of Android starts, and a scan that ends late can stop
    // that start (ADR-0296).
    static let frames: [UVCFrame] = (UVCFormats.all.first { $0.format == .mjpeg }?.frames ?? [])
        .filter { $0.width * $0.height <= 640 * 480 }

    // Frames a second at an interval of UVC's 100 ns units.
    static func rate(_ interval: UInt32) -> Int {
        Int((10_000_000 / Double(interval)).rounded())
    }
}

// The frame size and rate of the camera, by their places in `V4L2.frames`.
struct V4L2Mode: Codable, Hashable, Sendable {
    var frame = 0
    var interval = 0

    var isOffered: Bool {
        V4L2.frames.indices.contains(frame) && V4L2.frames[frame].intervals.indices.contains(interval)
    }

    var size: UVCFrame { V4L2.frames[frame] }
    var framesPerSecond: Int { V4L2.rate(size.intervals[interval]) }
    var period: Duration { .nanoseconds(Int64(size.intervals[interval]) * 100) }
    var stream: CameraStream {
        CameraStream(format: .mjpeg, width: size.width, height: size.height, framesPerSecond: framesPerSecond)
    }

    // The size nearest the one asked for by its number of pixels, at its first rate.
    init(width: UInt32, height: UInt32) {
        let wanted = Double(width) * Double(height)
        func distance(_ index: Int) -> Double {
            abs(Double(V4L2.frames[index].width * V4L2.frames[index].height) - wanted)
        }
        let exact = V4L2.frames.firstIndex { $0.width == Int(width) && $0.height == Int(height) }
        frame = exact ?? V4L2.frames.indices.min { distance($0) < distance($1) } ?? 0
    }

    init() {}

    // The rate nearest the one asked for; a rate of 0 is any.
    mutating func setRate(numerator: UInt32, denominator: UInt32) {
        guard numerator > 0, denominator > 0 else {
            interval = 0
            return
        }
        let wanted = Double(denominator) / Double(numerator)
        let rates = size.intervals.map { Double(V4L2.rate($0)) }
        interval = rates.indices.min { abs(rates[$0] - wanted) < abs(rates[$1] - wanted) } ?? 0
    }

    // struct v4l2_format with a v4l2_pix_format.
    var format: V4L2Payload {
        var payload = V4L2Payload(size: V4L2.Request.getFormat.size)
        payload[0] = V4L2.capture
        payload.set(size.width, at: 8)
        payload.set(size.height, at: 12)
        payload[16] = V4L2.motionJPEG
        // V4L2_FIELD_NONE; a compressed format has no bytes per line.
        payload[20] = 1
        payload.set(size.maxFrameSize, at: 28)
        // V4L2_COLORSPACE_JPEG.
        payload[32] = 7
        return payload
    }

    // struct v4l2_streamparm with a v4l2_captureparm: V4L2_CAP_TIMEPERFRAME and the period.
    var parameters: V4L2Payload {
        var payload = V4L2Payload(size: V4L2.Request.getParameters.size)
        payload[0] = V4L2.capture
        payload[4] = 0x1000
        payload[12] = 1
        payload.set(framesPerSecond, at: 16)
        return payload
    }
}

// The camera's one control, which Android's camera service looks up by its name for the side of the phone the camera is
// on. A driver's own control in V4L2's camera class.
enum V4L2LensControl {
    static let identifier: UInt32 = 0x009A_1000
    static let name = "LENS_FACING"
    // ANDROID_LENS_FACING_FRONT is 0, BACK 1 and EXTERNAL 2.
    static let back: UInt32 = 1
    static let largest: UInt32 = 2
    // V4L2_CTRL_FLAG_NEXT_CTRL and V4L2_CTRL_FLAG_NEXT_COMPOUND.
    private static let next: UInt32 = 0x8000_0000
    private static let nextCompound: UInt32 = 0x4000_0000

    static func isMeant(by asked: UInt32) -> Bool {
        if asked & next != 0 { return asked & 0x0FFF_FFFF < identifier }
        return asked & nextCompound == 0 && asked == identifier
    }

    // struct v4l2_queryctrl, or v4l2_query_ext_ctrl whose numbers are 64 bits wide: V4L2_CTRL_TYPE_INTEGER, read-only.
    static func description(extended: Bool) -> V4L2Payload {
        let request = extended ? V4L2.Request.queryExtendedControl : .queryControl
        var payload = V4L2Payload(size: request.size)
        payload[0] = identifier
        payload[4] = 1
        payload.set(name, at: 8, size: 32)
        let width = extended ? 8 : 4
        payload[40 + width] = largest
        payload[40 + 2 * width] = 1
        payload[40 + 3 * width] = back
        payload[40 + 4 * width] = 0x4
        if extended {
            payload[76] = 4
            payload[80] = 1
        }
        return payload
    }
}
