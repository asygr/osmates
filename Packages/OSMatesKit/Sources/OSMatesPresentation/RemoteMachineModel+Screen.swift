import CoreGraphics
import OSMatesApplication
import OSMatesDomain
import OSMatesScreenViewer
import OSMatesScreenWire

extension RemoteMachineModel.Phase {
    @MainActor init(_ screen: ScreenViewer, machine: String) {
        switch screen.phase {
        // The last picture stays under the words until the connection is back.
        case .paused, .connecting, .waiting: self = .opening
        case .live where screen.noPicture != 0:
            self = .held(RemoteViewReason(noPicture: screen.noPicture))
        case .live: self = screen.isStalled || !screen.hasPicture ? .opening : .showing
        case .ended(.machineStopped): self = .ended(.machineStopped)
        case .ended(.deviceRemoved): self = .ended(.notAllowed)
        case .ended(.malformed): self = .ended(.malformed)
        case .ended(.tooManyViewers):
            self = .refused(
                Explanation(ServiceError.remoteViewUnavailable(machine: machine, reason: .tooManyViews)))
        case .ended(.notOpened):
            self = .refused(Explanation(ServiceError.remoteUnavailable("the other Mac doesn't show this machine now")))
        }
    }
}

extension RemoteViewReason {
    // By the byte both tables share. What only the Mac says comes to the nearest.
    init(noPicture: UInt8) {
        self =
            Self.allCases.first { $0.code == noPicture }
            ?? (noPicture == NoPicture.noDisplay.rawValue ? .noDisplay : .captureFailed)
    }
}

extension RemoteMachineModel {
    // The pointer the view draws for the agent.
    public var shownAgentPointer: ViewPoint? {
        guard let screen else { return agentPointer }
        guard let display = screen.display else { return nil }
        return ViewPoint(
            epoch: DisplayEpoch(rawValue: UInt32(display.id)), x: Int(screen.pointer.place.x),
            y: Int(screen.pointer.place.y))
    }

    // More than one only when the machine has it.
    public var displays: [ScreenDisplay] { screen?.displays ?? [] }

    public var displayID: UInt8? {
        get { screen?.displayID }
        set { if let newValue { screen?.show(display: newValue) } }
    }

    // What the pointer over the display looks like. Nil leaves the Mac's own.
    public var pointerLook: ScreenPointer.Look? {
        guard let screen, screen.takesInput else { return nil }
        return screen.pointer.look
    }

    // Points of the window for a pixel of the machine's.
    public var pictureScale: Double {
        guard let display = screen?.display, let frame = pictureFrame(of: display) else { return 1 }
        return frame.width / Double(display.width)
    }

    // The pixels the window shows of a display, for the other Mac to send no more.
    public func show(width: Double, height: Double, scale: Double, framesPerSecond: Int) {
        guard width >= 1, height >= 1 else { return }
        screen?.setSize(
            .init(width: Int(width * scale), height: Int(height * scale)), framesPerSecond: framesPerSecond)
    }

    // Where the picture is in `bounds`, whole and centered.
    func pictureFrame(of display: ScreenDisplay) -> CGRect? {
        guard display.width > 0, display.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / Double(display.width), bounds.height / Double(display.height))
        let size = CGSize(width: Double(display.width) * scale, height: Double(display.height) * scale)
        return CGRect(
            x: bounds.x + (bounds.width - size.width) / 2, y: bounds.y + (bounds.height - size.height) / 2,
            width: size.width, height: size.height)
    }

    // A press or a scroll beside the picture goes nowhere. A move or a release there goes to the picture's edge.
    func point(_ event: Pointer, x: Double, y: Double, on screen: ScreenViewer) {
        guard let display = screen.display, let frame = pictureFrame(of: display) else { return }
        switch event {
        case .press, .scroll: guard frame.contains(CGPoint(x: x, y: y)) else { return }
        case .release, .move: break
        }
        let scale = Double(display.width) / frame.width
        screen.movePointer(to: CGPoint(x: (x - frame.minX) * scale, y: (y - frame.minY) * scale))
        switch event {
        case .press(let button): screen.setButtons(held.union(PointerButtons(button)))
        case .release(let button): screen.setButtons(held.subtracting(PointerButtons(button)))
        case .move: break
        case .scroll(let deltaX, let deltaY):
            scrolled.x += deltaX * 120
            scrolled.y += deltaY * 120
            let (dx, dy) = (scrolled.x.rounded(.towardZero), scrolled.y.rounded(.towardZero))
            scrolled = (scrolled.x - dx, scrolled.y - dy)
            screen.scroll(dx: Int(dx.clamped), dy: Int(dy.clamped))
            return
        }
        held = screen.takesInput ? held.with(event) : []
    }

    // The agent's pointer in `bounds`, while the agent drives.
    var screenPointerPlace: (x: Double, y: Double)? {
        guard let screen, phase == .showing, lease?.isPaused == false, let display = screen.display,
            let frame = pictureFrame(of: display)
        else { return nil }
        let scale = frame.width / Double(display.width)
        return (frame.minX + screen.pointer.place.x * scale, frame.minY + screen.pointer.place.y * scale)
    }
}

extension Double {
    fileprivate var clamped: Double { Swift.min(Swift.max(self, Double(Int16.min)), Double(Int16.max)) }
}

extension PointerButtons {
    init(_ button: MouseButton) {
        switch button {
        case .left: self = .left
        case .right: self = .right
        case .middle: self = .middle
        case .back: self = .back
        case .forward: self = .forward
        }
    }

    fileprivate func with(_ event: RemoteMachineModel.Pointer) -> PointerButtons {
        switch event {
        case .press(let button): union(PointerButtons(button))
        case .release(let button): subtracting(PointerButtons(button))
        case .move, .scroll: self
        }
    }
}
