import CoreMedia
import Testing

@testable import OSMatesScreenWire

@Suite(.timeLimit(.minutes(1))) struct ScreenWireTests {
    // The browser's code has the same numbers from the same file.
    @Test func theNumbersAreThoseOfTheVectors() throws {
        let vectors = try ScreenVectors()
        func milliseconds(_ time: Duration) -> Int { Int(time / .milliseconds(1)) }
        #expect(
            try vectors.numbers("limit") == [
                "largestToViewer": ScreenWire.largestToViewer, "largestToHost": ScreenWire.largestToHost,
                "displays": ScreenWire.maximumDisplays, "record": ScreenWire.maximumRecord,
                "pointerImage": ScreenWire.maximumPointerImage, "sound": ScreenWire.maximumSound,
                "clipboard": ScreenWire.maximumClipboard, "text": ScreenWire.maximumText,
                "pointerSlots": ScreenWire.pointerSlots.count,
                "firstKeyUsage": Int(ScreenWire.keyUsages.lowerBound),
                "lastKeyUsage": Int(ScreenWire.keyUsages.upperBound),
                "markInterval": milliseconds(ScreenWire.markInterval),
                "pingInterval": milliseconds(ScreenWire.pingInterval),
                "pingIntervalWithPictures": milliseconds(ScreenWire.pingIntervalWithPictures),
                "longestSilence": milliseconds(ScreenWire.longestSilence),
                "inputOnArrival": Int(InputClock.oldestOnArrival), "inputWhenTaken": Int(InputClock.oldestWhenTaken),
                "waitingInputs": ScreenWire.maximumWaitingInputs, "waitingBytes": ScreenWire.maximumWaitingBytes,
                "unreadBytes": ScreenWire.maximumUnreadBytes,
                "unansweredInputs": ScreenWire.maximumUnansweredInputs,
                "unansweredBytes": ScreenWire.maximumUnansweredBytes,
            ])
        #expect(
            try vectors.numbers("close")
                == Dictionary(uniqueKeysWithValues: ScreenClose.allCases.map { ("\($0)", Int($0.rawValue)) }))
        #expect(
            try vectors.numbers("no-picture")
                == Dictionary(uniqueKeysWithValues: NoPicture.allCases.map { ("\($0)", Int($0.rawValue)) }))
        for row in try vectors.rows("place") {
            let (pixel, side) = (try #require(Int(row.name)), try #require(Int(row.values[0])))
            #expect(String(ScreenWire.place(ofPixel: pixel, side: side)) == row.values[1], "\(pixel) of \(side)")
        }
    }

    @Test func everyPixelComesBack() {
        for side in [1, 2, 3, 768, 1200, 1366, 1600, 1920, 2560, 5120, 8191, 8192] {
            let wrong = (0..<side).first {
                ScreenWire.pixel(at: ScreenWire.place(ofPixel: $0, side: side), side: side) != $0
            }
            #expect(wrong == nil, "\(side)")
            #expect(ScreenWire.pixel(at: .max, side: side) == side - 1)
            #expect(ScreenWire.place(ofPixel: -5, side: side) == 0)
            #expect(ScreenWire.pixel(at: ScreenWire.place(ofPixel: side + 5, side: side), side: side) == side - 1)
        }
    }

    @Test func aCodecIsKnownByItsName() {
        #expect(VideoCodec(name: "avc1.640033") == .h264 && VideoCodec(name: "hvc1.1.6.L153.B0") == .hevc)
        for name in ["", "avc1", "avc3.640033", "av01.0.08M.08", "hev1.1.6.L153.B0"] {
            #expect(VideoCodec(name: name) == nil, "\(name)")
        }
        #expect(VideoCodec.allCases.map(\.atom) == ["avcC", "hvcC"])
        #expect(VideoCodec.allCases.map(\.type) == [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC])
        #expect(VideoCodec.allCases.map(\.flag) == [.h264, .hevc])
    }

    @Test func typedTextIsCutAndItsControlsAreKeys() throws {
        let long = String(repeating: "Tiếng Việt ", count: 200)
        let parts = ScreenInput.typing(long)
        #expect(parts.count > 1)
        #expect(parts.reduce("") { if case .text(let text) = $1 { $0 + text } else { $0 } } == long)
        for part in parts { _ = try ViewerMessage.input(milliseconds: 0, part).encoded() }
        let (enter, tab): (UInt16, UInt16) = (0x28, 0x2B)
        #expect(
            ScreenInput.typing("a\r\nb\t\u{7}") == [
                .text("a"), .key(usage: enter, isDown: true), .key(usage: enter, isDown: false), .text("b"),
                .key(usage: tab, isDown: true), .key(usage: tab, isDown: false),
            ])
        #expect(ScreenInput.typing("").isEmpty)
        // One character that no message holds.
        #expect(ScreenInput.typing("a" + String(repeating: "\u{301}", count: 600)).isEmpty)
    }

    @Test func twoMovesBecomeOne() {
        func moved(_ dx: Int16, _ dy: Int16) -> ScreenInput { .pointerRelative(buttons: .left, dx: dx, dy: dy) }
        func pointer(_ x: UInt16) -> ScreenInput { .pointer(display: 0, buttons: [], x: x, y: 0) }
        #expect(pointer(2).merged(after: pointer(1)) == pointer(2))
        #expect(moved(2, -1).merged(after: moved(3, 4)) == moved(5, 3))
        #expect(moved(1, 0).merged(after: moved(.max, 0)) == nil && moved(0, -1).merged(after: moved(0, .min)) == nil)
        #expect(pointer(1).merged(after: moved(1, 1)) == nil && moved(1, 1).merged(after: pointer(1)) == nil)
        let scroll = ScreenInput.scroll(dx: 0, dy: 120)
        #expect(scroll.merged(after: scroll) == nil && scroll.buttons == nil && moved(0, 0).buttons == .left)
    }
}
