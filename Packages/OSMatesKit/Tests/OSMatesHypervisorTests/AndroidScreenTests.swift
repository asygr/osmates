import CoreGraphics
import Foundation
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesHypervisor

// Android's turns, from the line on its kernel's console to the picture and the fingers (ADR-0296).
@Suite(.timeLimit(.minutes(1))) struct AndroidScreenTests {
    static let panel = (width: 1080, height: 2400)

    final class Turns: Sendable {
        let taken = Mutex<[(turn: ScreenTurn, at: ContinuousClock.Instant)]>([])
        var all: [ScreenTurn] { taken.withLock { $0.map(\.turn) } }
    }

    func write(_ text: String, to screen: AndroidScreen) {
        Array(text.utf8).withUnsafeBytes { screen.read($0) }
    }

    func waits(for condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(condition())
    }

    @Test(arguments: ScreenTurn.allCases) func takesTheLineOfATurn(_ turn: ScreenTurn) {
        let line = AndroidScreenFuzz.line(turn).dropLast()
        #expect(AndroidScreen.turn(in: Array(line.utf8), on: Self.panel) == turn)
        #expect(AndroidScreen.turn(in: Array("\(line)\r".utf8), on: Self.panel) == turn)
    }

    @Test(arguments: [
        "width=2400 height=1080 dpi=420 rotation=0", "width=1080 height=2400 dpi=420 rotation=90",
        "width=2400 height=1080 dpi=420 rotation=91", "width=2400 height=1080 dpi=420 rotation=-90",
        "width=2400 height=1080 dpi=420 rotation=+90", "width=2400 height=1080 dpi=420 rotation=090",
        "width=2400 height=1080 dpi=420 rotation=90 ", "width=2400  height=1080 dpi=420 rotation=90",
        "width=2400 height=1080 rotation=90", "width=2401 height=1080 dpi=420 rotation=90",
        "height=1080 width=2400 dpi=420 rotation=90", "width=2400 height=1080 dpi=999999 rotation=90", "",
    ]) func ignoresAnyOtherLine(_ words: String) {
        #expect(AndroidScreen.turn(in: Array((AndroidScreenFuzz.stamp + words).utf8), on: Self.panel) == nil)
    }

    // An app's own words reach the log, never with the kernel's stamp right before the reporter's name.
    @Test func ignoresTheLineInsideAnother() {
        let line = AndroidScreenFuzz.line(.quarter).dropLast()
        for text in [
            "app: \(line)", line.replacing("] Gce", with: "] app: ] Gce"), line.replacing("[   11", with: "11"),
        ] {
            #expect(AndroidScreen.turn(in: Array(text.utf8), on: Self.panel) == nil)
        }
        #expect(AndroidScreen.turn(in: Array(line.utf8), on: (2400, 1080)) == nil)
    }

    @Test func aLineInPiecesCountsAndAnEndlessOneDoesNot() async throws {
        let screen = AndroidScreen(interval: .zero, panel: { Self.panel }, turned: { _ in })
        let line = AndroidScreenFuzz.line(.quarter)
        write(String(line.prefix(50)), to: screen)
        write(String(line.dropFirst(50)), to: screen)
        try await waits { screen.turn == .quarter }
        write(String(repeating: "x", count: 100_000), to: screen)
        write(AndroidScreenFuzz.line(.half), to: screen)
        write(AndroidScreenFuzz.line(.threeQuarters), to: screen)
        try await waits { screen.turn == .threeQuarters }
    }

    @Test func manyTurnsBecomeTheLatestAtItsPace() async throws {
        let turns = Turns()
        let screen = AndroidScreen(
            interval: .milliseconds(200), panel: { Self.panel },
            turned: { turn in turns.taken.withLock { $0.append((turn, .now)) } })
        write(AndroidScreenFuzz.line(.quarter), to: screen)
        try await waits { turns.all == [.quarter] }
        for _ in 0..<500 {
            write(AndroidScreenFuzz.line(.none) + AndroidScreenFuzz.line(.quarter), to: screen)
        }
        write(AndroidScreenFuzz.line(.half), to: screen)
        try await waits { turns.all.last == .half }
        let taken = turns.taken.withLock(\.self)
        #expect(taken.count <= 3)
        #expect(zip(taken, taken.dropFirst()).allSatisfy { $1.at - $0.at >= .milliseconds(190) })
    }

    @Test func anAnswerOlderThanALineIsNone() async throws {
        let screen = AndroidScreen(interval: .zero, panel: { Self.panel }, turned: { _ in })
        let asked = screen.told
        write(AndroidScreenFuzz.line(.quarter), to: screen)
        try await waits { screen.turn == .quarter }
        screen.take(.none, askedAt: asked)
        try await Task.sleep(for: .milliseconds(20))
        #expect(screen.turn == .quarter)
        screen.take(.half, askedAt: screen.told)
        try await waits { screen.turn == .half }
        screen.reset()
        #expect(screen.turn == .none)
    }

    // The touchscreen's place under each point of the upright picture is the pixel that shows there.
    @Test(arguments: ScreenTurn.allCases) func thePictureAndThePointsTurnTheSameWay(_ turn: ScreenTurn) throws {
        let panel = (width: 3, height: 5)
        let pixels: [UInt8] = (0..<panel.width * panel.height).flatMap { [UInt8($0), 0, 0, 0xFF] }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(
            CGImage(
                width: panel.width, height: panel.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: panel.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
        let upright = try #require(AndroidScreen.upright(image, from: turn))
        let size = turn.turned(panel)
        #expect(upright.width == size.width && upright.height == size.height)
        let data = try #require(upright.dataProvider?.data) as Data
        for y in 0..<size.height {
            for x in 0..<size.width {
                let place = turn.place(x: x, y: y, on: panel)
                #expect(Int(data[y * upright.bytesPerRow + x * 4]) == place.y * panel.width + place.x)
            }
        }
    }
}
