import Foundation
import OSMatesScreenWire
import OSMatesTesting

// A message of the screen's socket at both ends: what a reader takes is within the limits and writes back as itself,
// and what `typing` makes of any text is something the Mac takes (ADR-0103, ADR-0265).
enum ScreenMessagesFuzz {
    static let target = FuzzTarget(
        name: "screen-messages", maximumSize: 8192,
        words: [0, 1, 16, 17, 32, 33, 255, 1024, 1025, 1275, 1276, UInt64(UInt16.max), UInt64(UInt32.max)],
        tokens: (Array(0x01...0x0C) + Array(0x41...0x4C)).map { [$0] } + [
            Array("avc1.640033".utf8), Array("👋🏽".utf8), Array("e\u{301}".utf8), Array("\u{FEFF}".utf8),
            Array("\r\n".utf8), [0xC2, 0x85],
        ],
        seeds: seeds
    ) { bytes in
        let data = Data(bytes)
        if let message = try? HostMessage.decode(data) { check(message) }
        if let message = try? ViewerMessage.decode(data) { check(message) }
        for input in ScreenInput.typing(String(decoding: bytes, as: UTF8.self)) {
            let message = ViewerMessage.input(milliseconds: 0, input)
            guard let written = try? message.encoded(), (try? ViewerMessage.decode(written)) == message else {
                fatalError("screen-messages: typed text the Mac refuses")
            }
        }
    }

    static func check(_ message: HostMessage) {
        guard let written = try? message.encoded(), (try? HostMessage.decode(written)) == message else {
            fatalError("screen-messages: a message to the viewer that doesn't write back as itself")
        }
        switch message {
        case .displays(let displays):
            guard displays.count <= ScreenWire.maximumDisplays, Set(displays.map(\.id)).count == displays.count,
                displays.allSatisfy({ $0.width > 0 && $0.height > 0 })
            else { fatalError("screen-messages: displays past their limits") }
        case .configuration(let made):
            guard made.width > 0, made.height > 0 else { fatalError("screen-messages: a picture without a side") }
        case .pointerImage(let image):
            guard ScreenWire.pointerSlots.contains(image.slot) else {
                fatalError("screen-messages: a slot past the last")
            }
        case .sound(_, let packet):
            guard packet.count <= ScreenWire.maximumSound else { fatalError("screen-messages: sound past its limit") }
        case .frame, .pointer, .inputDone, .clipboardChanged, .clipboard, .status, .mark: break
        }
    }

    static func check(_ message: ViewerMessage) {
        guard let written = try? message.encoded(), (try? ViewerMessage.decode(written)) == message else {
            fatalError("screen-messages: a message to the Mac that doesn't write back as itself")
        }
        switch message {
        case .view(let view):
            guard view.frameRate > 0, view.displays.count <= ScreenWire.maximumDisplays,
                Set(view.displays.map(\.id)).count == view.displays.count,
                view.displays.allSatisfy({ $0.width > 0 && $0.height > 0 })
            else { fatalError("screen-messages: a view past its limits") }
        case .input(_, .text(let text)):
            guard !text.isEmpty, text.utf8.count <= ScreenWire.maximumText,
                !text.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) })
            else { fatalError("screen-messages: text the machine can't type") }
        case .input, .frameDone, .keyFrame, .setClipboard, .getClipboard, .markSeen: break
        }
    }

    static let kinds: Set = [
        "host", "host-later", "host-unknown", "host-bad", "viewer", "viewer-later", "viewer-unknown", "viewer-bad",
    ]

    // Every message of the vectors, by its kind and name.
    static let seeds: [FuzzSeed] = {
        let file = FuzzCorpus.root.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "OSMatesRemoteAPI/Vectors/screen.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            fatalError("screen-messages: no vectors at \(file.path)")
        }
        return text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            guard words.count == 3, kinds.contains(String(words[0])) else { return nil }
            let digits = words[2] == "-" ? [] : Array(words[2])
            return FuzzSeed(
                "\(words[0])-\(words[1])",
                stride(from: 0, to: digits.count, by: 2).map { at in
                    guard let byte = UInt8(String(digits[at...at + 1]), radix: 16) else {
                        fatalError("screen-messages: \(words[1]) isn't bytes")
                    }
                    return byte
                })
        }
    }()
}
