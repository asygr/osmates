#if DEBUG
    import OSMatesScreenWire
    import SwiftUI

    // Without it a UI test could only see that a gesture did something by the pixels of the picture.
    struct ReceivedInputView: View {
        var body: some View {
            if StagedScene.receivedInput != nil {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    Text(verbatim: StagedScene.receivedInput ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("receivedInput")
                }
                .allowsHitTesting(false)
            }
        }
    }

    // The last inputs, moves and scrolls in a row as one.
    struct InputLog {
        private var lines: [(name: String, values: [Int])] = []
        private var buttons: PointerButtons = []

        init(_ inputs: [ScreenInput]) {
            for input in inputs { add(input) }
        }

        var text: String {
            lines.suffix(8).map { ([$0.name] + $0.values.map(String.init)).joined(separator: " ") }
                .joined(separator: ", ")
        }

        private mutating func add(_ input: ScreenInput) {
            switch input {
            case .key(let usage, let isDown): lines.append((isDown ? "down" : "up", [Int(usage)]))
            case .text(let text): lines.append(("text \(text)", []))
            case .scroll(let dx, let dy):
                let last = lines.last?.name == "scroll" ? lines.removeLast().values : [0, 0]
                lines.append(("scroll", [last[0] + Int(dx), last[1] + Int(dy)]))
            case .pointer(_, let new, let x, let y):
                defer { buttons = new }
                let name =
                    if new == buttons {
                        new.isEmpty ? "move" : "drag"
                    } else {
                        new.isSubset(of: buttons) ? "release" : new.contains(.right) ? "right" : "left"
                    }
                if ["move", "drag"].contains(name), lines.last?.name == name { lines.removeLast() }
                lines.append(
                    (name, [ScreenWire.pixel(at: x, side: 2560), ScreenWire.pixel(at: y, side: 1600)]))
            case .pointerRelative: break
            }
        }
    }
#endif
