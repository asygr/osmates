import Foundation
import Testing

@testable import OSMatesScreenWire

@Suite(.timeLimit(.minutes(1))) struct MessageTests {
    static let host: [String: HostMessage] = [
        "displays": .displays([
            ScreenDisplay(id: 0, isPrimary: true, width: 1920, height: 1200),
            ScreenDisplay(id: 1, isPrimary: false, width: 2560, height: 1600, x: -2560, y: 40),
        ]),
        "configuration": .configuration(
            VideoConfiguration(
                display: 0, configuration: 3, width: 1920, height: 1200, codec: "avc1.640033",
                record: Data([1, 0x64, 0, 0x33]))),
        "frame": .frame(
            VideoFrame(
                display: 0, configuration: 3, isKey: true, sequence: 7, microseconds: 5_000_000_000,
                data: Data([0, 0, 0, 1, 0x65]))),
        "pointerImage": .pointerImage(PointerImage(slot: 2, hotX: 4, hotY: 5, png: Data([0x89, 0x50]))),
        "pointer": .pointer(display: 0, slot: 2, x: 32768, y: 1),
        "sound": .sound(microseconds: 20_000, packet: Data([0xFC, 1, 2])),
        "inputDone": .inputDone(through: 41),
        "clipboardChanged": .clipboardChanged(serial: 9, bytes: 12),
        "clipboard": .clipboard(serial: 9, text: "xin chào 👋"),
        "status": .status(picture: NoPicture.locked.rawValue, takesInput: true),
        "mark": .mark(3),
        "noDisplays": .displays([]),
        "clipboardWithByteOrderMark": .clipboard(serial: 1, text: "\u{FEFF}a"),
        "statusOfLaterVersion": .status(picture: 200, takesInput: false),
    ]

    static let viewer: [String: ViewerMessage] = [
        "view": .view(
            ViewRequest(
                codecs: [.h264, .hevc], frameRate: 60, wantsSound: true,
                displays: [ViewRequest.Display(id: 0, width: 2622, height: 1206)])),
        "frameDone": .frameDone(display: 0, sequence: 7, isShown: true, heldMicroseconds: 4200),
        "keyFrame": .keyFrame(display: 1),
        "key": .input(milliseconds: 100, .key(usage: 0xE3, isDown: true)),
        "pointer": .input(milliseconds: 101, .pointer(display: 1, buttons: [.left, .back], x: 1, y: 65535)),
        "pointerRelative": .input(milliseconds: 102, .pointerRelative(buttons: [], dx: -3, dy: 500)),
        "scroll": .input(milliseconds: 103, .scroll(dx: 0, dy: -120)),
        "text": .input(milliseconds: 104, .text("Tiếng Việt 日本語")),
        "setClipboard": .setClipboard("a\nb"),
        "getClipboard": .getClipboard(serial: 9),
        "markSeen": .markSeen(3, milliseconds: 1234),
        "viewPaused": .view(ViewRequest(codecs: .h264, frameRate: 60, wantsSound: false, displays: [])),
        "viewOfTwo": .view(
            ViewRequest(
                codecs: .h264, frameRate: 30, wantsSound: false,
                displays: [
                    ViewRequest.Display(id: 0, width: 1280, height: 800),
                    ViewRequest.Display(id: 4, width: 65535, height: 1),
                ])),
        "keyUp": .input(milliseconds: 110, .key(usage: 0x28, isDown: false)),
        "clipboardEmptied": .setClipboard(""),
    ]

    let vectors: ScreenVectors

    init() throws { vectors = try ScreenVectors() }

    @Test func theBytesAreThoseOfTheVectors() throws {
        let (host, viewer) = (try vectors.messages("host"), try vectors.messages("viewer"))
        #expect(Set(host.map(\.name)) == Set(Self.host.keys) && Set(viewer.map(\.name)) == Set(Self.viewer.keys))
        for (name, bytes) in host {
            #expect(try Self.host[name]?.encoded() == bytes, "\(name)")
            #expect(try HostMessage.decode(bytes) == Self.host[name], "\(name)")
        }
        for (name, bytes) in viewer {
            #expect(try Self.viewer[name]?.encoded() == bytes, "\(name)")
            #expect(try ViewerMessage.decode(bytes) == Self.viewer[name], "\(name)")
        }
    }

    // A message may lie in the middle of what was read.
    @Test func aSliceReadsLikeItsCopy() throws {
        for (name, bytes) in try vectors.messages("host") {
            #expect(try HostMessage.decode((Data([9, 9]) + bytes).dropFirst(2)) == Self.host[name], "\(name)")
        }
    }

    @Test func whatALaterVersionAddsIsPassedOver() throws {
        for (name, bytes) in try vectors.messages("host-later") {
            #expect(try HostMessage.decode(bytes) == Self.host[name], "\(name)")
        }
        for (name, bytes) in try vectors.messages("viewer-later") {
            #expect(try ViewerMessage.decode(bytes) == Self.viewer[name], "\(name)")
        }
        for (name, bytes) in try vectors.messages("host-unknown") {
            #expect(try HostMessage.decode(bytes) == nil, "\(name)")
        }
        for (name, bytes) in try vectors.messages("viewer-unknown") {
            #expect(try ViewerMessage.decode(bytes) == nil, "\(name)")
        }
    }

    @Test func whatBreaksTheFormatIsRefused() throws {
        for (name, bytes) in try vectors.messages("host-bad") {
            #expect(throws: ScreenWire.Problem.malformed, "\(name)") { try HostMessage.decode(bytes) }
        }
        for (name, bytes) in try vectors.messages("viewer-bad") {
            #expect(throws: ScreenWire.Problem.malformed, "\(name)") { try ViewerMessage.decode(bytes) }
        }
    }

    // Each at its limit, and one byte or one display past it.
    @Test func theLargestOfEachArrivesAndNothingLarger() throws {
        func displays(_ count: Int) -> [ScreenDisplay] {
            (0..<count).map { ScreenDisplay(id: UInt8($0), isPrimary: $0 == 0, width: 1, height: 1) }
        }
        func configuration(_ codec: Int, _ record: Int) -> VideoConfiguration {
            VideoConfiguration(
                display: 0, configuration: 0, width: 1, height: 1, codec: String(repeating: "a", count: codec),
                record: Data(count: record))
        }
        let hosts: [(HostMessage, HostMessage)] = [
            (.displays(displays(16)), .displays(displays(17))),
            (.configuration(configuration(255, 0)), .configuration(configuration(256, 0))),
            (
                .configuration(configuration(255, ScreenWire.maximumRecord)),
                .configuration(configuration(0, ScreenWire.maximumRecord + 1))
            ),
            (.frame(Self.frame(ScreenWire.largestToViewer - 16)), .frame(Self.frame(ScreenWire.largestToViewer - 15))),
            (
                .pointerImage(
                    PointerImage(slot: 32, hotX: 0, hotY: 0, png: Data(count: ScreenWire.maximumPointerImage))),
                .pointerImage(
                    PointerImage(slot: 1, hotX: 0, hotY: 0, png: Data(count: ScreenWire.maximumPointerImage + 1)))
            ),
            (
                .sound(microseconds: 0, packet: Data(count: ScreenWire.maximumSound)),
                .sound(microseconds: 0, packet: Data(count: ScreenWire.maximumSound + 1))
            ),
            (
                .clipboard(serial: 0, text: String(repeating: "a", count: ScreenWire.maximumClipboard)),
                .clipboard(serial: 0, text: String(repeating: "a", count: ScreenWire.maximumClipboard - 1) + "é")
            ),
        ]
        for (largest, larger) in hosts {
            #expect(try HostMessage.decode(largest.encoded()) == largest)
            #expect(throws: ScreenWire.Problem.malformed) { try larger.encoded() }
        }
        let viewers: [(ViewerMessage, ViewerMessage)] = [
            (Self.view(displays: 16), Self.view(displays: 17)),
            (
                .setClipboard(String(repeating: "a", count: ScreenWire.maximumClipboard)),
                .setClipboard(String(repeating: "a", count: ScreenWire.maximumClipboard + 1))
            ),
            (
                .input(milliseconds: 0, .text(String(repeating: "a", count: ScreenWire.maximumText))),
                .input(milliseconds: 0, .text(String(repeating: "a", count: ScreenWire.maximumText + 1)))
            ),
        ]
        for (largest, larger) in viewers {
            #expect(try ViewerMessage.decode(largest.encoded()) == largest)
            #expect(throws: ScreenWire.Problem.malformed) { try larger.encoded() }
        }
    }

    // The reader's own limits, for bytes that no writer here would make.
    @Test func aReaderRefusesWhatIsTooLongByItself() throws {
        for (type, header, limit) in [
            (0x03, 15, ScreenWire.largestToViewer - 16), (0x04, 0, ScreenWire.maximumPointerImage),
            (0x09, 4, ScreenWire.maximumClipboard),
        ] {
            // The pointer image's header starts with a slot.
            let start = Data([UInt8(type)]) + (type == 0x04 ? Data([1, 0, 0, 0, 0]) : Data(count: header))
            #expect(try HostMessage.decode(start + Data(count: limit)) != nil, "\(type)")
            #expect(throws: ScreenWire.Problem.malformed, "\(type)") {
                try HostMessage.decode(start + Data(count: limit + 1))
            }
        }
        #expect(try ViewerMessage.decode(Data([0x49]) + Data(count: ScreenWire.maximumClipboard)) != nil)
        #expect(throws: ScreenWire.Problem.malformed) {
            try ViewerMessage.decode(Data([0x49]) + Data(count: ScreenWire.maximumClipboard + 1))
        }
        // A type it doesn't know has a limit too.
        #expect(try ViewerMessage.decode(Data([0x7F]) + Data(count: ScreenWire.largestToHost - 1)) == nil)
        #expect(throws: ScreenWire.Problem.malformed) {
            try ViewerMessage.decode(Data([0x7F]) + Data(count: ScreenWire.largestToHost))
        }
    }

    @Test func aWriterRefusesWhatNoReaderTakes() {
        let one = ScreenDisplay(id: 3, isPrimary: true, width: 1, height: 1)
        let flat = ScreenDisplay(id: 4, isPrimary: false, width: 1, height: 0)
        let hosts: [HostMessage] = [
            .displays([one, one]), .displays([one, flat]),
            .configuration(
                VideoConfiguration(display: 0, configuration: 0, width: 0, height: 1, codec: "", record: Data())),
            .pointerImage(PointerImage(slot: 0, hotX: 0, hotY: 0, png: Data())),
            .pointerImage(PointerImage(slot: 33, hotX: 0, hotY: 0, png: Data())),
        ]
        for message in hosts { #expect(throws: ScreenWire.Problem.malformed) { try message.encoded() } }
        let shown = ViewRequest.Display(id: 1, width: 1, height: 1)
        let viewers: [ViewerMessage] = [
            .view(ViewRequest(codecs: .h264, frameRate: 0, wantsSound: false, displays: [shown])),
            .view(ViewRequest(codecs: .h264, frameRate: 1, wantsSound: false, displays: [shown, shown])),
            .view(
                ViewRequest(
                    codecs: .h264, frameRate: 1, wantsSound: false, displays: [.init(id: 1, width: 0, height: 1)])),
            .input(milliseconds: 0, .text("")), .input(milliseconds: 0, .text("a\u{1B}[A")),
        ]
        for message in viewers { #expect(throws: ScreenWire.Problem.malformed) { try message.encoded() } }
    }

    // The fuzz target has more of these; this one runs with the package alone.
    @Test func cutAndChangedMessagesAreReadOrRefused() throws {
        var generator = Generator(state: 1)
        let samples = try ["host", "host-later", "host-bad", "viewer", "viewer-later", "viewer-bad"].flatMap {
            try vectors.messages($0).map(\.bytes)
        }.filter { !$0.isEmpty }
        var taken = 0
        for _ in 0..<40_000 {
            var bytes = try #require(samples.randomElement(using: &generator))
            for _ in 0..<Int.random(in: 0...3, using: &generator) {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator)
            }
            bytes = bytes.prefix(Int.random(in: 0...bytes.count, using: &generator))
            if let read = try? HostMessage.decode(bytes) {
                taken += 1
                #expect(try HostMessage.decode(read.encoded()) == read)
            }
            if let read = try? ViewerMessage.decode(bytes) {
                taken += 1
                #expect(try ViewerMessage.decode(read.encoded()) == read)
            }
        }
        #expect(taken > 1000)
    }

    static func frame(_ count: Int) -> VideoFrame {
        VideoFrame(display: 0, configuration: 0, isKey: false, sequence: 1, microseconds: 0, data: Data(count: count))
    }

    static func view(displays: Int) -> ViewerMessage {
        .view(
            ViewRequest(
                codecs: .h264, frameRate: 60, wantsSound: false,
                displays: (0..<displays).map { ViewRequest.Display(id: UInt8($0), width: 1, height: 1) }))
    }

    // SplitMix64.
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ value >> 30) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ value >> 27) &* 0x94D0_49BB_1331_11EB
            return value ^ value >> 31
        }
    }
}
