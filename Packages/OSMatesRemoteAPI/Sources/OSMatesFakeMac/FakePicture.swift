#if os(watchOS)
    import OSMatesScreenWire

    // An Apple Watch shows no screen.
    final class FakePicture: Sendable {
        let messages = AsyncStream<HostMessage> { $0.finish() }

        init(_ look: ScreenLook, display: ScreenDisplay) {}
        func show(_ view: ViewRequest) {}
        func frameDone(_ sequence: UInt32) {}
        func sendKeyFrame() {}
        func take(_ input: ScreenInput) {}
        func stop() {}
    }
#else
    import CoreGraphics
    import CoreText
    import Foundation
    import ImageIO
    import OSMatesScreenWire

    // Encodes a look when something on it changes: a blinking cursor, what is typed, and a ring where a click went.
    final class FakePicture: Sendable {
        private enum Order: Sendable {
            case view(ViewRequest)
            case done(UInt32)
            case key
            case input(ScreenInput)
            case blink
            case sound(at: UInt64, Data)
        }

        let messages: AsyncStream<HostMessage>
        private let order: AsyncStream<Order>.Continuation
        private let work: Task<Void, Never>
        private let blinking: Task<Void, Never>

        init(_ look: ScreenLook, display: ScreenDisplay) {
            let (messages, message) = AsyncStream.makeStream(of: HostMessage.self)
            let (orders, order) = AsyncStream.makeStream(of: Order.self)
            self.messages = messages
            self.order = order
            work = Task.detached {
                let painter = Painter(
                    look, display: display, send: { message.yield($0) }, chime: { Self.chime(from: $0, to: order) })
                for await order in orders {
                    switch order {
                    case .view(let view): painter?.show(view)
                    case .done(let sequence): painter?.done(sequence)
                    case .key: painter?.sendKeyFrame()
                    case .input(let input): painter?.take(input)
                    case .blink: painter?.blink()
                    case .sound(let time, let packet): painter?.sound(at: time, packet)
                    }
                }
                message.finish()
            }
            blinking = Task {
                while (try? await Task.sleep(for: .milliseconds(600))) != nil { order.yield(.blink) }
            }
        }

        // At the pace it is heard, as the Mac captures it. A burst is late sound, which a viewer leaves out.
        private static func chime(from start: UInt64, to order: AsyncStream<Order>.Continuation) -> Task<Void, Never> {
            Task {
                let begin = ContinuousClock.now
                for (index, packet) in FakeSound.chime.enumerated() {
                    guard (try? await Task.sleep(until: begin + .milliseconds(20) * index, clock: .continuous)) != nil
                    else { return }
                    order.yield(.sound(at: start + UInt64(index) * 20_000, packet))
                }
            }
        }

        func show(_ view: ViewRequest) { order.yield(.view(view)) }
        func frameDone(_ sequence: UInt32) { order.yield(.done(sequence)) }
        func sendKeyFrame() { order.yield(.key) }
        func take(_ input: ScreenInput) { order.yield(.input(input)) }

        func stop() {
            blinking.cancel()
            order.finish()
        }
    }

    // Used by one task alone.
    private final class Painter {
        private static let mostText = 60

        private let look: ScreenLook
        private let image: CGImage
        private let display: ScreenDisplay
        private let send: (HostMessage) -> Void
        private let chime: (UInt64) -> Task<Void, Never>
        private var sounding: Task<Void, Never>?
        private var lastSound: UInt64 = 0
        private let opened = ScreenClock.seconds
        private var encoder: FakeEncoder?
        private var configuration: UInt8 = 0
        private var sequence: UInt32 = 0
        private var shown: UInt32 = 0
        private var needsFrame = false
        private var needsKey = false
        private var wantsSound = false
        private var text = ""
        private var isShifted = false
        private var hasCursor = true
        private var pointer = CGPoint.zero
        private var buttons: PointerButtons = []
        private var clicked: CGPoint?

        init?(
            _ look: ScreenLook, display: ScreenDisplay, send: @escaping (HostMessage) -> Void,
            chime: @escaping (UInt64) -> Task<Void, Never>
        ) {
            guard let source = CGImageSourceCreateWithData(look.image as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            self.look = look
            self.image = image
            self.display = display
            self.send = send
            self.chime = chime
        }

        deinit { sounding?.cancel() }

        // MARK: - What changes the picture

        func show(_ view: ViewRequest) {
            if view.wantsSound, !wantsSound { startChime() }
            wantsSound = view.wantsSound
            guard let asked = view.displays.first(where: { $0.id == display.id }), view.codecs.contains(.h264) else {
                encoder = nil
                return
            }
            // It fits the display into what the viewer shows and never enlarges it.
            let scale = min(
                1, Double(asked.width) / Double(display.width), Double(asked.height) / Double(display.height))
            let width = max(2, Int(Double(display.width) * scale) & ~1)
            let height = max(2, Int(Double(display.height) * scale) & ~1)
            guard encoder?.width != width || encoder?.height != height else { return }
            encoder = FakeEncoder(width: width, height: height)
            configuration &+= 1
            needsKey = true
            // The frames of the old size are answered too, and don't hold up the first of the new one.
            shown = sequence
            draw()
        }

        func done(_ sequence: UInt32) {
            shown = max(shown, sequence)
            if needsFrame { draw() }
        }

        func sendKeyFrame() {
            needsKey = true
            draw()
        }

        func blink() {
            hasCursor.toggle()
            clicked = nil
            draw()
        }

        func take(_ input: ScreenInput) {
            switch input {
            case .text(let new): text += new
            case .key(let usage, let isDown): press(usage, isDown)
            case .pointer(_, let buttons, let x, let y):
                pointer = CGPoint(
                    x: ScreenWire.pixel(at: x, side: Int(display.width)),
                    y: ScreenWire.pixel(at: y, side: Int(display.height)))
                if !buttons.subtracting(self.buttons).isEmpty {
                    clicked = pointer
                    if wantsSound { startChime() }
                }
                self.buttons = buttons
                guard clicked != nil else { return }
            case .pointerRelative, .scroll: return
            }
            text = String(text.suffix(Self.mostText))
            hasCursor = true
            draw()
        }

        private func press(_ usage: UInt16, _ isDown: Bool) {
            if usage == 0xE1 || usage == 0xE5 { isShifted = isDown }
            guard isDown else { return }
            switch usage {
            case 0x04...0x1D:
                let letter = String(UnicodeScalar(UInt8(97 + usage - 4)))
                text += isShifted ? letter.uppercased() : letter
            case 0x1E...0x26: text += String(usage - 0x1D)
            case 0x27: text += "0"
            case 0x28, 0x29: text = ""
            case 0x2A: _ = text.popLast()
            case 0x2C: text += " "
            case 0x2D: text += "-"
            case 0x37: text += "."
            case 0x38: text += "/"
            default: break
            }
        }

        // MARK: -

        private func draw() {
            guard let encoder else { return }
            // Two on the way at most, as the Mac waits for a viewer that is slow.
            guard sequence - shown < 2 else {
                needsFrame = true
                return
            }
            needsFrame = false
            guard let frame = encoder.encode(isKey: needsKey, paint) else { return }
            let isFirst = needsKey
            needsKey = false
            if isFirst {
                guard let record = frame.record else {
                    needsKey = true
                    return
                }
                send(
                    .configuration(
                        VideoConfiguration(
                            display: display.id, configuration: configuration, width: UInt16(encoder.width),
                            height: UInt16(encoder.height), codec: frame.codec, record: record)))
            }
            sequence += 1
            send(
                .frame(
                    VideoFrame(
                        display: display.id, configuration: configuration, isKey: frame.isKey, sequence: sequence,
                        microseconds: microseconds, data: frame.data)))
        }

        private var microseconds: UInt64 { UInt64((ScreenClock.seconds - opened) * 1_000_000) }

        // In the display's pixels, from the bottom left corner.
        private func paint(_ context: CGContext) {
            let (width, height) = (CGFloat(display.width), CGFloat(display.height))
            context.scaleBy(x: CGFloat(context.width) / width, y: CGFloat(context.height) / height)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            defer { drawClick(in: context) }
            guard !text.isEmpty || look.placeholder == 0 else { return }
            let box = look.typing
            let bottom = height - box.maxY
            let font = CTFontCreateWithName("Menlo" as CFString, box.width / 0.602, nil)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: text,
                    attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): Self.color(look.ink),
                    ]))
            let length = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.setFillColor(Self.color(look.paper))
            context.fill(
                CGRect(x: box.minX, y: bottom, width: max(length + box.width, look.placeholder), height: box.height))
            context.textPosition = CGPoint(x: box.minX, y: bottom + box.height * 0.24)
            CTLineDraw(line, context)
            if hasCursor {
                context.setFillColor(Self.color(look.ink))
                context.fill(CGRect(x: box.minX + length, y: bottom, width: box.width, height: box.height))
            }
        }

        private func drawClick(in context: CGContext) {
            guard let clicked else { return }
            context.setStrokeColor(Self.color([0.2, 0.6, 1]))
            context.setLineWidth(6)
            context.strokeEllipse(
                in: CGRect(
                    x: clicked.x - 28, y: CGFloat(display.height) - clicked.y - 28, width: 56, height: 56))
        }

        private static func color(_ value: SIMD3<Double>) -> CGColor {
            CGColor(srgbRed: value.x, green: value.y, blue: value.z, alpha: 1)
        }

        private func startChime() {
            sounding?.cancel()
            sounding = chime(microseconds)
        }

        func sound(at time: UInt64, _ packet: Data) {
            // One of the chime before can still be on its way here, and the times never go back.
            guard wantsSound, time >= lastSound else { return }
            lastSound = time
            send(.sound(microseconds: time, packet: packet))
        }
    }
#endif
