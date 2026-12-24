import CoreGraphics
import Foundation
import ImageIO
import OSMatesFakeMac
import OSMatesScreenWire
import Synchronization
import UniformTypeIdentifiers

@testable import OSMatesScreenViewer

let display = ScreenDisplay(id: 0, isPrimary: true, width: 1920, height: 1200)
let second = ScreenDisplay(id: 1, isPrimary: false, width: 1280, height: 800, x: 1920)

@MainActor final class FakeRenderer: ScreenRendering {
    var configurations: [VideoConfiguration] = []
    var frames: [UInt32] = []
    var shows = true
    var clearCount = 0

    func configure(_ configuration: VideoConfiguration) { configurations.append(configuration) }
    func show(_ frame: VideoFrame) -> Bool {
        frames.append(frame.sequence)
        return shows
    }
    func clear() { clearCount += 1 }
}

final class FakeSpeaker: SoundPlaying {
    private let state = Mutex<[Data]>([])
    var packets: [Data] { state.withLock { $0 } }

    func play(_ packet: Data) { state.withLock { $0.append(packet) } }
    func stop() {}
}

// Opens the views a test prepared, one after the other.
final class Opener: Sendable {
    private let state: Mutex<(results: [Result<FakeScreen, ScreenViewer.OpenFailure>], count: Int)>

    init(_ results: Result<FakeScreen, ScreenViewer.OpenFailure>...) { state = Mutex((results, 0)) }

    var count: Int { state.withLock { $0.count } }

    func open() throws(ScreenViewer.OpenFailure) -> any ScreenChannel {
        let next = state.withLock { state -> Result<FakeScreen, ScreenViewer.OpenFailure> in
            state.count += 1
            return state.results.isEmpty ? .failure(.passing) : state.results.removeFirst()
        }
        return try next.get().channel
    }
}

func frame(_ sequence: UInt32, on display: UInt8 = 0, isKey: Bool = true) -> HostMessage {
    .frame(
        VideoFrame(
            display: display, configuration: 1, isKey: isKey, sequence: sequence, microseconds: 0, data: Data([1])))
}

// False once ten seconds are over.
@MainActor func eventually(_ isTrue: () -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(10)
    while !isTrue() {
        guard ContinuousClock.now < end else { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

func look(width: Int, height: Int) -> ScreenLook? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    guard let image = context.makeImage(),
        let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { return nil }
    return ScreenLook(
        image: data as Data, typing: CGRect(x: 40, y: 40, width: 12, height: 24), ink: [1, 1, 1], paper: [0, 0, 0])
}
