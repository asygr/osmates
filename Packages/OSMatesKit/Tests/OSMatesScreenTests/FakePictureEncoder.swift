import CoreVideo
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesScreenWire
import OSMatesTesting
import OSMatesVideo
import Synchronization

@testable import OSMatesScreen

// A screen's encoders without VideoToolbox, on which a hosted runner can wait for good: each picture is the canvas's
// green in the encoder's size, and each frame weighs what the test says.
final class FakeEncoders: Sendable {
    struct Frame: Hashable, Sendable {
        var number: Int?
        var isKey: Bool
        var quantizer: Int
        var settings: PictureEncoderSettings
    }

    private struct State {
        var asked: [PictureEncoderSettings] = []
        var ended = 0
        var frames: [Frame] = []
        var weigh: @Sendable (Frame) -> Int = { _ in 2000 }
        var failures = 0
        var drops = 0
        var silences = 0
        var late: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())

    var asked: [PictureEncoderSettings] { state.withLock { $0.asked } }
    var ended: Int { state.withLock { $0.ended } }
    var frames: [Frame] { state.withLock { $0.frames } }
    func weigh(_ weigh: @escaping @Sendable (Frame) -> Int) { state.withLock { $0.weigh = weigh } }
    func fail(_ times: Int) { state.withLock { $0.failures = times } }
    func drop(_ frames: Int) { state.withLock { $0.drops = frames } }
    // The next frames get no answer until `answerLate`.
    func hush(_ frames: Int) { state.withLock { $0.silences = frames } }

    // The oldest of them.
    func answerLate() {
        state.withLock { $0.late.isEmpty ? nil : $0.late.removeFirst() }?()
    }

    @Sendable func make(
        _ settings: PictureEncoderSettings, _ bitRate: Double, _ frameRate: Double
    ) throws -> any PictureEncoder {
        try state.withLock { state in
            state.asked.append(settings)
            guard state.failures == 0 else {
                state.failures -= 1
                throw ScreenEncoder.Failure(status: -12902)
            }
        }
        return FakePictureEncoder(settings, encoders: self)
    }

    fileprivate func encoded(_ frame: Frame) -> EncodedPicture? {
        state.withLock { state in
            state.frames.append(frame)
            guard state.drops == 0 else {
                state.drops -= 1
                return nil
            }
            return EncodedPicture(
                isKey: frame.isKey, data: Data(count: state.weigh(frame)),
                format: frame.isKey ? .init(codec: "avc1.640028", record: Data([1, 0x64, 0, 0x28])) : nil)
        }
    }

    fileprivate func answer(_ done: @escaping @Sendable () -> Void) {
        let isSilent = state.withLock { state in
            guard state.silences > 0 else { return false }
            state.silences -= 1
            state.late.append(done)
            return true
        }
        if !isSilent { done() }
    }

    fileprivate func oneEnded() { state.withLock { $0.ended += 1 } }
}

private final class FakePictureEncoder: PictureEncoder {
    let settings: PictureEncoderSettings
    private let encoders: FakeEncoders

    init(_ settings: PictureEncoderSettings, encoders: FakeEncoders) {
        (self.settings, self.encoders) = (settings, encoders)
    }

    func picture(of canvas: CVPixelBuffer) throws -> CVPixelBuffer {
        CVPixelBufferLockBaseAddress(canvas, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(canvas, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(canvas) else { throw ScreenEncoder.Failure(status: -1) }
        let row = CVPixelBufferGetBytesPerRow(canvas)
        let (width, height) = (CVPixelBufferGetWidth(canvas), CVPixelBufferGetHeight(canvas))
        return try PictureChangeTests.buffer(width: settings.width, height: settings.height) { x, y in
            let place = y * height / settings.height * row + x * width / settings.width * 4 + 1
            return base.load(fromByteOffset: place, as: UInt8.self)
        }
    }

    func encode(
        _ picture: CVPixelBuffer, at seconds: Double, key: Bool, quantizer: Int,
        done: @escaping @Sendable (EncodedPicture?) -> Void
    ) throws {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let read = CVPixelBufferGetBaseAddressOfPlane(picture, 0).flatMap { base in
            TestPicture.read { x, y in
                x < settings.width ? base.load(fromByteOffset: y * row + x, as: UInt8.self) : 0
            }
        }
        let made = encoders.encoded(.init(number: read?.number, isKey: key, quantizer: quantizer, settings: settings))
        encoders.answer { done(made) }
    }

    func setBitRate(_ bitRate: Double) {}
    func invalidate() { encoders.oneEnded() }
}

// A machine's canvas that a test draws, with one viewer on it.
final class DrawnSource: CanvasSource, ViewSource, Sendable {
    let canvas = ViewCanvasBuffer()
    private let viewer = Mutex<(any CanvasViewer)?>(nil)

    var isWatched: Bool { viewer.withLock { $0 != nil } }

    func attach(
        _ view: UUID, _ make: @Sendable (any ViewCanvas, @escaping @Sendable () -> Void) -> any CanvasViewer
    ) async -> @Sendable () async -> Void {
        let made = make(canvas, {})
        viewer.withLock { $0 = made }
        return { [weak self] in
            self?.viewer.withLock { $0 = nil }
            await made.end()
        }
    }

    func open(_ view: UUID, write: @escaping @Sendable (ViewMessage) -> Void) async throws -> any ViewPicture {
        throw CocoaError(.featureUnsupported)
    }

    func show(_ picture: TestPicture, _ number: Int, isDown: Bool = false) async {
        guard let image = picture.draw(number, isDown: isDown) else { return }
        canvas.draw(image)
        let size = ViewPixels(width: picture.width, height: picture.height)
        await viewer.withLock { $0 }?.canvasChanged(Self.change(size))
    }

    func hold(_ reason: RemoteViewReason) async { await viewer.withLock { $0 }?.held(reason) }

    static func change(_ size: ViewPixels) -> CanvasChange {
        CanvasChange(epoch: DisplayEpoch(rawValue: 1), display: size, mode: size, size: size, startsAnew: false)
    }
}
