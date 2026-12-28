import CoreGraphics
import Foundation
import ImageIO
import OSMatesDomain
import OSMatesHypervisor
import Synchronization
import UniformTypeIdentifiers

// A tone in place of the Mac's microphone, and nothing for its speakers.
enum TestTone {
    static let frequency = 440.0

    static let host = HypervisorEngine.SoundHost(
        startOutput: { _ in
            .init(
                write: { _ in }, buffered: { 0 }, isPaced: false, device: { "nothing" }, latency: { nil },
                underruns: { 0 }, stop: {})
        },
        startInput: { _ in
            let position = Mutex(0)
            return .init(
                available: { 0 },
                read: { buffer in
                    let start = position.withLock { position in
                        defer { position += buffer.count }
                        return position
                    }
                    for index in buffer.indices {
                        let phase = 2 * Double.pi * frequency * Double(start + index) / 48_000
                        buffer[index] = Int16(8000 * sin(phase))
                    }
                    return buffer.count
                }, isPaced: false, device: { "a 440 Hz tone" }, latency: { nil }, stop: {})
        }, microphoneAccess: { .granted }, requestMicrophoneAccess: { $0(true) })
}

// Colour bars with a white square that goes round in 30 steps, in place of the Mac's camera.
enum TestPicture {
    static let host = HypervisorEngine.CameraHost(
        start: { _, stream, _ in
            guard stream.format == .mjpeg else { throw ProbeError.usage("the test picture is MJPEG") }
            let frames = (0..<30).compactMap { picture(stream, step: $0) }
            guard frames.count == 30 else { throw ProbeError.usage("no JPEG encoder") }
            let started = ContinuousClock.now
            return .init(
                newest: { frames[Int((ContinuousClock.now - started) / .seconds(1) * 30) % 30] },
                device: "a test picture", stop: {})
        }, blank: { picture($0, step: nil) }, access: { .granted }, requestAccess: { $0(true) })

    private static func picture(_ stream: CameraStream, step: Int?) -> Data? {
        let (width, height) = (stream.width, stream.height)
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let step {
            for bar in 0..<8 {
                context.setFillColor(
                    red: bar & 2 == 0 ? 0.75 : 0, green: bar & 4 == 0 ? 0.75 : 0, blue: bar & 1 == 0 ? 0.75 : 0,
                    alpha: 1)
                context.fill(CGRect(x: width * bar / 8, y: 0, width: width / 8, height: height))
            }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            let side = height / 6
            context.fill(CGRect(x: (width - side) * step / 29, y: height / 2, width: side, height: side))
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
            let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
