import CoreGraphics
import CoreVideo
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Synchronization
import Testing

@testable import OSMatesVideo

// A machine's picture for its views: the guest's capture and the engine's framebuffer (ADR-0174).
@Suite(.timeLimit(.minutes(1))) struct ViewSourcesTests {
    static let size = ViewPixels(width: 64, height: 64)

    static func frame(_ sequence: UInt64, full: Bool, token: UInt64 = 0, shade: UInt8 = 0x40) -> [CaptureEvent] {
        [
            .rect(CaptureRect(x: 0, y: 0, width: 64, height: 64, pixels: Data(repeating: shade, count: 64 * 64 * 4))),
            .frame(CaptureFrameEnd(sequence: sequence, isFull: full, token: token)),
        ]
    }

    static let format = CaptureEvent.format(CaptureFormat(size: size, mode: size, pixelFormat: .bgra, source: .x11))

    static func send(_ events: [CaptureEvent], on channel: FakeCaptureChannel) {
        for event in events {
            channel.send(event)
        }
    }

    final class Display: Sendable {
        let state = Mutex(
            DisplayState(frame: FrameID(epoch: DisplayEpoch(rawValue: 7), number: 1), width: 1280, height: 800))

        func read() -> DisplayState { state.withLock { $0 } }
    }

    // A closed connection holds the view on its last picture; the next one's full frame resumes it.
    @Test func aClosedConnectionHoldsTheViewUntilTheNextOnesFullFrame() async throws {
        let opened = Mutex<[FakeCaptureChannel]>([])
        let display = Display()
        let source = GuestScreenSource(
            open: {
                let channel = FakeCaptureChannel()
                opened.withLock { $0.append(channel) }
                return channel
            }, display: { display.read() },
            timing: GuestScreenSource.Timing(reconnect: .milliseconds(10), display: .milliseconds(10)))
        let (watcher, leave) = try await Self.watch(source, every: .milliseconds(16))
        try await eventually(timeout: .seconds(20)) { opened.withLock { $0.first?.given } == [2] }
        let first = try #require(opened.withLock { $0.first })
        Self.send([Self.format] + Self.frame(1, full: true), on: first)
        try await eventually(timeout: .seconds(20)) { watcher.resumes == 1 }

        first.fail()

        try await eventually(timeout: .seconds(20)) { watcher.held.contains(.captureFailed) }
        try await eventually(timeout: .seconds(20)) {
            opened.withLock { $0.count == 2 && !$0[1].given.isEmpty }
        }
        let second = try #require(opened.withLock { $0.last })
        Self.send([Self.format] + Self.frame(1, full: true), on: second)
        try await eventually(timeout: .seconds(20)) { watcher.resumes == 2 }
        await leave()
    }

    // A span's end asks for a full frame by token, and what the guest read before the request changes nothing.
    @Test func aResizedDisplayWaitsForAFullFrameReadAfterIt() async throws {
        let (channel, display) = (FakeCaptureChannel(), Display())
        let source = GuestScreenSource(
            open: { channel }, display: { display.read() },
            timing: GuestScreenSource.Timing(linger: .milliseconds(100), display: .milliseconds(10)))
        let (watcher, leave) = try await Self.watch(source, every: .milliseconds(16))
        try await eventually(timeout: .seconds(20)) { channel.given == [2] }
        Self.send([Self.format] + Self.frame(1, full: true), on: channel)
        try await eventually(timeout: .seconds(20)) { watcher.changes.count == 1 }

        display.state.withLock { $0.isResizing = true }
        try await Task.sleep(for: .milliseconds(50))
        display.state.withLock { state in
            state = DisplayState(frame: FrameID(epoch: DisplayEpoch(rawValue: 8), number: 1), width: 1280, height: 800)
        }
        try await eventually(timeout: .seconds(20)) { channel.fullsAsked == 1 }
        let before = watcher.changes.count
        Self.send(Self.frame(2, full: true, token: 0), on: channel)
        try await Task.sleep(for: .milliseconds(200))
        #expect(watcher.changes.count == before)
        Self.send(Self.frame(3, full: true, token: 1), on: channel)
        try await eventually(timeout: .seconds(20)) { watcher.changes.last?.epoch == DisplayEpoch(rawValue: 8) }
        await leave()
    }

    @Test func anAgentTooOldHoldsTheViewAndIsAskedAgain() async throws {
        let opens = Mutex(0)
        let source = GuestScreenSource(
            open: {
                opens.withLock { $0 += 1 }
                throw CaptureOpenFailure.agentTooOld
            }, display: { Display().read() },
            timing: GuestScreenSource.Timing(reconnect: .milliseconds(10), retry: .milliseconds(50)))
        let (watcher, leave) = try await Self.watch(source, every: .milliseconds(16))
        try await eventually(timeout: .seconds(20)) { watcher.held.contains(.agentTooOld) }
        try await eventually(timeout: .seconds(20)) { opens.withLock { $0 } >= 2 }
        await leave()
    }

    private final class Watcher: CanvasViewer {
        private struct State {
            var changes: [CanvasChange] = []
            var held: [RemoteViewReason] = []
            var resumes = 0
            var hasEnded = false
        }

        let interval: Duration
        let inFlight = 0
        let canvas: any ViewCanvas
        private let state = Mutex(State())

        init(_ canvas: any ViewCanvas, every interval: Duration) { (self.canvas, self.interval) = (canvas, interval) }

        var changes: [CanvasChange] { state.withLock { $0.changes } }
        var held: [RemoteViewReason] { state.withLock { $0.held } }
        var resumes: Int { state.withLock { $0.resumes } }
        var hasEnded: Bool { state.withLock { $0.hasEnded } }

        func canvasChanged(_ change: CanvasChange) { state.withLock { $0.changes.append(change) } }
        func held(_ reason: RemoteViewReason) { state.withLock { $0.held.append(reason) } }
        func resumed() { state.withLock { $0.resumes += 1 } }
        func tick() {}
        func end() { state.withLock { $0.hasEnded = true } }
    }

    private static func watch(
        _ source: any CanvasSource, every interval: Duration
    ) async throws -> (Watcher, @Sendable () async -> Void) {
        let made = Mutex<Watcher?>(nil)
        let leave = await source.attach(UUID()) { canvas, _ in
            let watcher = Watcher(canvas, every: interval)
            made.withLock { $0 = watcher }
            return watcher
        }
        return (try #require(made.withLock { $0 }), leave)
    }

    // The source by itself would look once an hour.
    @Test func anEngineIsLookedAtAsFastAsItsFastestViewer() async throws {
        let looks = Mutex(UInt64(0))
        let image = try #require(Self.image(width: 800, height: 600))
        let source = EngineViewSource(
            frames: { _ in
                let number = looks.withLock { looks in
                    looks += 1
                    return looks
                }
                return (image, FrameID(epoch: DisplayEpoch(rawValue: 3), number: number))
            },
            display: {
                DisplayState(frame: FrameID(epoch: DisplayEpoch(rawValue: 3), number: 1), width: 800, height: 600)
            },
            interval: .seconds(3600))
        let (fast, leaveFast) = try await Self.watch(source, every: .milliseconds(5))
        let (slow, leaveSlow) = try await Self.watch(source, every: .seconds(3600))
        try await eventually(timeout: .seconds(20)) { fast.changes.count >= 10 && slow.changes.count >= 5 }
        #expect(fast.changes[0].size == ViewPixels(width: 800, height: 600) && fast.changes[0].startsAnew)
        #expect(!fast.changes[1].startsAnew)
        #expect(fast.canvas.withCanvas { CVPixelBufferGetWidth($0) } == 800)

        await leaveSlow()
        await leaveFast()
        #expect(slow.hasEnded && fast.hasEnded)
        // One look may be under way.
        let last = looks.withLock { $0 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(looks.withLock { $0 } <= last + 1, "nobody looks at a machine without viewers")
    }

    @Test func aGuestsCaptureFillsTheCanvasOfItsViewer() async throws {
        let (channel, display) = (FakeCaptureChannel(), Display())
        let source = GuestScreenSource(
            open: { channel }, display: { display.read() },
            timing: GuestScreenSource.Timing(linger: .milliseconds(100), display: .milliseconds(10)))
        let (watcher, leave) = try await Self.watch(source, every: .milliseconds(16))
        #expect(watcher.held == [.agentNotUp])
        try await eventually(timeout: .seconds(20)) { channel.given == [2] }
        Self.send([Self.format] + Self.frame(1, full: true, shade: 0x80), on: channel)
        try await eventually(timeout: .seconds(20)) { watcher.changes.count == 1 }
        #expect(watcher.resumes == 1)
        #expect(watcher.changes[0].display == ViewPixels(width: 1280, height: 800))
        #expect(watcher.changes[0].size == Self.size)
        let shade = watcher.canvas.withCanvas { buffer in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return CVPixelBufferGetBaseAddress(buffer)?.load(as: UInt8.self)
        }
        #expect(shade == 0x80)
        await leave()
        #expect(watcher.hasEnded)
        try await eventually(timeout: .seconds(20)) { channel.isClosed }
    }

    @Test func aCanvasTakesARectsRowsWhereTheFormatPutsThem() throws {
        let canvas = ViewCanvasBuffer()
        #expect(canvas.reset(to: ViewPixels(width: 64, height: 64), format: .yuv420v))
        let luma = Data(repeating: 0x10, count: 4 * 2)
        let chroma = Data(repeating: 0x80, count: 4 * 1)
        canvas.apply([CaptureRect(x: 2, y: 2, width: 4, height: 2, pixels: luma + chroma)], format: .yuv420v)
        let read = canvas.withCanvas { buffer -> (UInt8, UInt8, UInt8) in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
            let c = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
            let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            return (y[3 * yStride + 5], y[1 * yStride + 5], c[1 * cStride + 2])
        }
        #expect(read?.0 == 0x10 && read?.1 != 0x10 && read?.2 == 0x80)
        #expect(!canvas.reset(to: ViewPixels(width: 8192, height: 8192), format: .bgra), "past the canvas cap")
    }

    static func image(width: Int, height: Int) -> CGImage? {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context?.makeImage()
    }
}
