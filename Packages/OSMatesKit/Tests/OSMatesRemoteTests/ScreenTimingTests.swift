import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesPlatform
import OSMatesScreen
import OSMatesScreenWire
import OSMatesTesting
import OSMatesVideo
import Synchronization
import Testing

@testable import OSMatesRemote

// How old a picture is when a viewer has it decoded, and what a screen costs: a made desktop through the worker's
// encoder, both processes' code, TLS, the WebSocket and a made link, all in one process and on one clock. It runs when
// asked for, on a Mac that does nothing else.
@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["OSMATES_SCREEN_TIMING"] != nil, "set OSMATES_SCREEN_TIMING"))
struct ScreenTimingTests {
    private static let (width, height) = (1920, 1200)

    enum Scene: String, Sendable {
        // Text that scrolls at 60 pictures a second, a new page every two seconds, a press and its answer, and one
        // picture that stays.
        case scroll, pages, press, still
    }

    struct Trial: Sendable, CustomTestStringConvertible {
        var scene: Scene
        var link: (rate: Double, roundTrip: Double)?
        // At most so many ms at the median, from the numbers this design was chosen by and a fifth more.
        var limit: Double?

        var testDescription: String {
            let way = link.map { "\(Int($0.rate / 1e6)) Mbit/s \(Int($0.roundTrip * 1000)) ms" } ?? "loopback"
            return "\(scene.rawValue), \(way)"
        }
    }

    private static let trials: [Trial] = [
        Trial(scene: .scroll, limit: 15), Trial(scene: .scroll, link: (5e6, 0.06), limit: 59),
        Trial(scene: .scroll, link: (5e6, 0.15), limit: 115), Trial(scene: .scroll, link: (20e6, 0.06), limit: 55),
        Trial(scene: .scroll, link: (20e6, 0.15), limit: 105), Trial(scene: .pages, link: (5e6, 0.06), limit: 245),
        Trial(scene: .pages, link: (20e6, 0.06), limit: 150), Trial(scene: .press, limit: 40),
        Trial(scene: .press, link: (5e6, 0.06), limit: 115), Trial(scene: .press, link: (20e6, 0.15), limit: 210),
        Trial(scene: .still),
    ]

    // The machine's canvas, told of each picture as it is drawn.
    private final class Source: CanvasSource, ViewSource, Sendable {
        let canvas = ViewCanvasBuffer()
        private let viewer = Mutex<(any CanvasViewer)?>(nil)
        private let ticking = Mutex<Task<Void, Never>?>(nil)

        var isWatched: Bool { viewer.withLock { $0 != nil } }

        func attach(
            _ view: UUID, _ make: @Sendable (any ViewCanvas, @escaping @Sendable () -> Void) -> any CanvasViewer
        ) async -> @Sendable () async -> Void {
            let made = make(canvas, {})
            viewer.withLock { $0 = made }
            ticking.withLock {
                $0 = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(500))
                        await made.tick()
                    }
                }
            }
            return { [self] in
                ticking.withLock { $0?.cancel() }
                viewer.withLock { $0 = nil }
                await made.end()
            }
        }

        func open(_ view: UUID, write: @escaping @Sendable (ViewMessage) -> Void) async throws -> any ViewPicture {
            throw CocoaError(.featureUnsupported)
        }

        func show(_ image: CGImage) async -> Double {
            let begun = ScreenClock.seconds
            canvas.draw(image)
            let drawn = ScreenClock.seconds - begun
            let size = ViewPixels(width: image.width, height: image.height)
            await viewer.withLock { $0 }?.canvasChanged(
                CanvasChange(
                    epoch: DisplayEpoch(rawValue: 1), display: size, mode: size, size: size, startsAnew: false))
            return drawn
        }
    }

    // Decodes and answers as an iPhone does.
    private final class Viewer: Sendable {
        struct Shown: Sendable {
            var number: Int
            var isDown: Bool
            var at: Double
            var bytes: Int
        }

        private struct State {
            var client: ScreenSocketClient?
            var shown: [Shown] = []
            var configuration: UInt8?
            var bytes = 0
            var frames = 0
        }

        private let state = Mutex(State())
        private let decoder = ScreenDecoder()

        func connect(_ port: Int, _ path: String, as identity: DeviceIdentity) {
            let client = ScreenSocketClient(port, path, as: identity) { [weak self] data, at in self?.take(data, at) }
            state.withLock { $0.client = client }
        }

        var client: ScreenSocketClient? { state.withLock { $0.client } }
        var shown: [Shown] { state.withLock { $0.shown } }
        var bytes: Int { state.withLock { $0.bytes } }
        var frames: Int { state.withLock { $0.frames } }

        func send(_ message: ViewerMessage) { try? client?.send(message) }

        private func take(_ data: Data, _ at: Double) {
            guard let message = try? HostMessage.decode(data) else { return }
            switch message {
            case .configuration(let made):
                guard let codec = VideoCodec(name: made.codec),
                    decoder.configure(
                        codec.type, atom: codec.atom, record: made.record, width: Int(made.width),
                        height: Int(made.height))
                else { return }
                state.withLock { $0.configuration = made.configuration }
            case .frame(let frame):
                state.withLock {
                    $0.bytes += data.count
                    $0.frames += 1
                }
                decoder.decode(frame.data) { [weak self] image in
                    let now = ScreenClock.seconds
                    if let read = image.flatMap(ScreenDecoder.read) {
                        self?.state.withLock {
                            $0.shown.append(
                                Shown(number: read.number, isDown: read.isDown, at: now, bytes: frame.data.count))
                        }
                    }
                    self?.send(
                        .frameDone(
                            display: frame.display, sequence: frame.sequence, isShown: image != nil,
                            heldMicroseconds: UInt32((now - at) * 1e6)))
                }
            case .mark(let number):
                send(.markSeen(number, milliseconds: UInt32(truncatingIfNeeded: ScreenClock.milliseconds)))
            default: break
            }
        }
    }

    private struct Rig {
        let listener: RemoteAPIListener
        let link: SlowLink?
        let source = Source()
        let machine = FakeScreenMachine(width: ScreenTimingTests.width, height: ScreenTimingTests.height)
        let viewer = Viewer()
        let screen: any MachineScreen

        init(_ trial: Trial) async throws {
            let (studio, phone) = (try DeviceTLSTests.identity(), try DeviceTLSTests.identity())
            let mac = ScreenWorld([phone])
            listener = try await RemoteAPIListener(
                port: 0, identity: studio, state: ScreenWorld.state([phone]), service: mac, screen: SocketPairs.screen,
                terminal: { try SocketPairs.stream($0) })
            try await mac.isServing()
            let client = RemoteAPIClient(listener.port, as: phone)
            client.send("POST /v1/machines/build-01/views HTTP/1.1\r\nHost: studio\r\nContent-Length: 0\r\n\r\n")
            let body = try #require(try await client.answer()).body
            let path = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["path"] as? String
            let worker = SocketPairs.screen(try #require(mac.views.workers.first))
            screen = try await ScreenHost().open(
                UUID(), source: source, sound: nil, channel: worker, machine: machine)
            let port = listener.port
            link = try trial.link.map { try SlowLink(to: port, rate: $0.rate, roundTrip: $0.roundTrip) }
            viewer.connect(link?.port ?? port, try #require(path), as: phone)
            try await eventually { [source] in source.isWatched }
            let (width, height) = (UInt16(ScreenTimingTests.width), UInt16(ScreenTimingTests.height))
            viewer.send(
                .view(
                    ViewRequest(
                        codecs: [.h264, .hevc], frameRate: 60, wantsSound: false,
                        displays: [.init(id: 0, width: width, height: height)])))
        }

        var isDown: Bool {
            for case .action(let action, _) in machine.taken.reversed() {
                switch action {
                case .buttonDown: return true
                case .buttonUp: return false
                default: continue
                }
            }
            return false
        }

        func end() async {
            viewer.client?.cancel()
            await screen.end(.closed)
            await listener.close()
            link?.stop()
        }
    }

    private static func processor() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private static func spread(_ times: [Double]) -> (median: Double, text: String) {
        guard !times.isEmpty else { return (.infinity, "none") }
        let sorted = times.sorted()
        func at(_ share: Double) -> Double { sorted[min(sorted.count - 1, Int(share * Double(sorted.count)))] }
        return (at(0.5), String(format: "n=%d median=%.1f p95=%.1f max=%.1f", sorted.count, at(0.5), at(0.95), at(1)))
    }

    @Test(arguments: trials) func aPicturesWayToTheViewer(_ trial: Trial) async throws {
        let rig = try await Rig(trial)
        let content: TestPicture.Content = trial.scene == .scroll ? .scroll : trial.scene == .pages ? .pages : .typing
        let picture = TestPicture(content, width: Self.width, height: Self.height)
        var ready: [Int: Double] = [:]
        // Of that a picture's way into the canvas, which the machine's own pictures have too.
        var drawn: [Double] = []
        var pressed: [Double] = []
        func show(_ number: Int, isDown: Bool = false) async throws {
            let image = try #require(picture.draw(number, isDown: isDown))
            ready[number] = ScreenClock.seconds
            let took = await rig.source.show(image)
            drawn.append(took * 1000)
        }
        try await show(1)
        try await eventually { !rig.viewer.shown.isEmpty }
        // The first picture gets sharp, and the pacer knows the link.
        try await Task.sleep(for: .seconds(2))

        let (begun, spent, sent, made) = (ScreenClock.seconds, Self.processor(), rig.viewer.bytes, rig.viewer.frames)
        let seconds = trial.scene == .pages ? 20.0 : 10
        var (number, wasDown, nextPress) = (1, false, begun + 0.5)
        let interval = trial.scene == .pages ? 2.0 : 1.0 / 60
        for tick in 0... {
            let due = begun + Double(tick) * interval
            if due > ScreenClock.seconds { try await Task.sleep(for: .seconds(due - ScreenClock.seconds)) }
            guard ScreenClock.seconds - begun < seconds else { break }
            switch trial.scene {
            case .still: continue
            case .press:
                // The last has time for its answer.
                if ScreenClock.seconds >= nextPress, ScreenClock.seconds - begun < seconds - 0.5 {
                    // In step with nothing, or each press would wait alike for the next picture.
                    nextPress = ScreenClock.seconds + .random(in: 0.35...0.45)
                    let buttons: PointerButtons = pressed.count.isMultiple(of: 2) ? .left : []
                    pressed.append(ScreenClock.seconds)
                    rig.viewer.send(
                        .input(
                            milliseconds: UInt32(truncatingIfNeeded: ScreenClock.milliseconds),
                            .pointer(display: 0, buttons: buttons, x: 100, y: 100)))
                }
                let isDown = rig.isDown
                guard isDown != wasDown else { continue }
                wasDown = isDown
            case .scroll, .pages: break
            }
            number += 1
            try await show(number, isDown: wasDown)
        }
        let time = ScreenClock.seconds - begun
        let processor = (Self.processor() - spent) / time * 100
        try await Task.sleep(for: .seconds(1))
        let shown = rig.viewer.shown.filter { $0.at > begun }
        let (bytes, frames) = (rig.viewer.bytes - sent, rig.viewer.frames - made)
        await rig.end()

        var times: [Double] = []
        if trial.scene == .press {
            for (index, at) in pressed.enumerated() {
                let answer = shown.first { $0.at > at && $0.isDown == index.isMultiple(of: 2) }
                if let answer { times.append((answer.at - at) * 1000) }
            }
            #expect(times.count == pressed.count)
        } else {
            var seen: Set<Int> = [1]
            for one in shown where seen.insert(one.number).inserted {
                if let at = ready[one.number] { times.append((one.at - at) * 1000) }
            }
        }
        let (median, text) = Self.spread(times)
        print(
            "screen timing | \(trial.testDescription) | \(text) ms | canvas \(String(format: "%.1f", Self.spread(drawn).median)) ms | \(frames) frames of \(number - 1) pictures | "
                + String(
                    format: "%.2f Mbit/s | %.0f%% of a core | queue peak %d KB", Double(bytes) * 8 / time / 1e6,
                    processor, (rig.link?.peak ?? 0) / 1000))
        if let limit = trial.limit { #expect(median < limit) }
        if trial.scene == .still { #expect(frames == 0 && processor < 5) }
    }
}
