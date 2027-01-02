import OSMatesMobilePresentation
import OSMatesScreenViewer
import OSMatesScreenWire
import SwiftUI
import UIKit

enum TouchMode: String, CaseIterable {
    // A finger moves the pointer, wherever it is on the screen.
    case trackpad
    // A finger is where it touches.
    case direct

    // A finger covers less of a large screen.
    static var standard: TouchMode { UIDevice.current.userInterfaceIdiom == .pad ? .direct : .trackpad }
}

// The machine's picture, and what fingers, a pointer and keys do on it.
struct ScreenCanvas: UIViewRepresentable {
    let model: ScreenModel
    let layer: ScreenLayer
    // Shown until the first frame.
    let still: UIImage?
    // What the picture keeps clear of.
    let insets: EdgeInsets
    // What lies over it.
    let bars: EdgeInsets
    let touch: TouchMode
    // The picture is as wide as the screen, and the part with the pointer shows.
    let fillsWidth: Bool
    @Binding var isTyping: Bool

    func makeUIView(context: Context) -> ScreenCanvasView { ScreenCanvasView(model: model, layer: layer) }

    func updateUIView(_ view: ScreenCanvasView, context: Context) {
        view.touch = touch
        view.show(
            still: still, insets: PictureLayout.Edges(insets), bars: PictureLayout.Edges(bars), fillsWidth: fillsWidth)
        view.setTyping(isTyping) { isTyping = $0 }
    }

    static func dismantleUIView(_ view: ScreenCanvasView, coordinator: ()) { view.end() }
}

extension PictureLayout.Edges {
    fileprivate init(_ insets: EdgeInsets) {
        self.init(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
    }
}

final class ScreenCanvasView: UIView {
    var touch = TouchMode.standard

    private let model: ScreenModel
    private var viewer: ScreenViewer { model.viewer }
    private let scroll = ZoomView()
    private let picture = PictureView()
    private let pointer = PointerView()
    private let field: KeyboardField

    private var insets = PictureLayout.Edges()
    private var bars = PictureLayout.Edges()
    private var fillsWidth = false
    private var placing: PictureLayout?
    private var sizeReport: Task<Void, Never>?

    private let drag = UIPanGestureRecognizer()
    private let twoFingerScroll = UIPanGestureRecognizer()
    private let wheel = UIPanGestureRecognizer()
    private let hold = UILongPressGestureRecognizer()
    private var travelled = CGPoint.zero
    private var holdStart = CGPoint.zero
    private var isDragging = false
    private var hadControl = false
    private var taps = TapPlaces()
    private var steps = WheelSteps()

    init(model: ScreenModel, layer: ScreenLayer) {
        self.model = model
        field = KeyboardField(model: model)
        super.init(frame: .zero)
        picture.host(layer.layer)
        scroll.delegate = self
        scroll.addSubview(picture)
        scroll.addSubview(pointer)
        // Behind the picture, where it is on the screen and takes the keyboard but isn't seen.
        insertSubview(field, at: 0)
        addSubview(scroll)
        scroll.canPan = { [weak self] in self.map { $0.pansPicture || $0.isTouching } ?? true }
        scroll.pointerTouched = { [weak self] touch, event in self?.pointerTouched(touch, event) }
        addGestures()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func end() {
        viewer.letGo()
        sizeReport?.cancel()
    }

    // MARK: - Layout

    func show(still: UIImage?, insets: PictureLayout.Edges, bars: PictureLayout.Edges, fillsWidth: Bool) {
        if picture.still.image !== still { picture.still.image = still }
        guard insets != self.insets || bars != self.bars || fillsWidth != self.fillsWidth else { return }
        self.insets = insets
        self.bars = bars
        self.fillsWidth = fillsWidth
        setNeedsLayout()
    }

    private var displaySize: CGSize? {
        if let display = viewer.display { return CGSize(width: Int(display.width), height: Int(display.height)) }
        return picture.still.image?.size
    }

    // UIKit runs this again when what it read of the models changes.
    override func updateProperties() {
        super.updateProperties()
        pointer.look = isInControl && !isTouching ? viewer.pointer.look : .hidden
        // One finger is the machine's, so two move the picture.
        scroll.panGestureRecognizer.minimumNumberOfTouches = isTouching ? 2 : 1
        // The machine measures its own long press.
        hold.minimumPressDuration = isTouching ? 0.15 : 0.4
        picture.alpha = opacity
        picture.still.isHidden = viewer.hasPicture
        // So that a new display or a turned one is laid out.
        if let size = displaySize, size != laidOutDisplay { setNeedsLayout() }
        placePointer()
        guard isInControl != hadControl else { return }
        hadControl = isInControl
        if isInControl { takeKeys() } else { _ = resignFirstResponder() }
    }

    private var isInControl: Bool { model.isInControl }
    private var isDirect: Bool { touch == .direct || model.isTouchscreen }
    // A finger on the picture is a finger on the machine's own touchscreen.
    private var isTouching: Bool { isInControl && model.isTouchscreen }

    // Only when something of the person's asks for it: a menu that is open needs the keys itself.
    private func takeKeys() {
        if isInControl, !field.isFirstResponder, !isFirstResponder { _ = becomeFirstResponder() }
    }

    private var opacity: CGFloat {
        switch model.cover {
        case nil: 1
        case .connecting, .reconnecting, .stalled: 0.35
        case .noPicture, .mac, .machineOff, .machineGone, .tooManyViewers, .ended: 0
        }
    }

    private var laidOutDisplay: CGSize?

    override func layoutSubviews() {
        super.layoutSubviews()
        field.frame = CGRect(
            x: (insets.left + bounds.width - insets.right) / 2, y: (insets.top + bounds.height - insets.bottom) / 2,
            width: 1, height: 1)
        scroll.frame = bounds
        laidOutDisplay = displaySize
        guard let size = displaySize,
            let new = PictureLayout(view: bounds.size, edges: insets, bars: bars, display: size, fillsWidth: fillsWidth)
        else { return }
        let isResized = new.base != placing?.base
        placing = new
        if isResized {
            let zoom = scroll.zoomScale
            scroll.zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: new.base)
            scroll.contentSize = new.base
            scroll.maximumZoomScale = new.largestZoom
            scroll.zoomScale = min(zoom, new.largestZoom)
        }
        let zoom = scroll.zoomScale
        setInset()
        scroll.contentOffset = new.offset(
            from: isResized && zoom == 1 ? new.rest(at: 1) : scroll.contentOffset, at: zoom)
        placePointer()
        followPointer()
        reportSize()
    }

    private func setInset() {
        guard let inset = placing?.inset(at: scroll.zoomScale) else { return }
        scroll.contentInset = UIEdgeInsets(top: inset.top, left: inset.left, bottom: inset.bottom, right: inset.right)
    }

    private func reportSize() {
        let scale = traitCollection.displayScale
        // Zoomed in, it shows a part of the display with all of the machine's pixels.
        guard let placing else { return }
        let size =
            scroll.zoomScale > 1.05
            ? placing.display : CGSize(width: placing.base.width * scale, height: placing.base.height * scale)
        guard size.width >= 1 else { return }
        let rate = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : window?.screen.maximumFramesPerSecond ?? 60
        let new = ScreenViewer.Size(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
        sizeReport?.cancel()
        // A turn and a pinch pass many sizes, and each new one starts the Mac's encoder again.
        sizeReport = Task { [viewer] in
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            viewer.setSize(new, framesPerSecond: rate)
        }
    }

    // MARK: - The pointer

    private func placePointer() {
        guard let placing else { return }
        let place = viewer.pointer.place
        let scale = placing.scale(at: scroll.zoomScale)
        pointer.place(at: CGPoint(x: (place.x + 0.5) * scale, y: (place.y + 0.5) * scale), scale: scale)
    }

    private func followPointer() {
        guard let placing, isInControl else { return }
        let offset = placing.offset(
            following: viewer.pointer.place, from: scroll.contentOffset, at: scroll.zoomScale)
        if offset != scroll.contentOffset { scroll.contentOffset = offset }
    }

    private func pixel(under finger: CGPoint) -> CGPoint {
        placing?.pixel(under: finger, offset: scroll.contentOffset, at: scroll.zoomScale) ?? .zero
    }

    // MARK: - Keys

    func setTyping(_ isTyping: Bool, _ changed: @escaping (Bool) -> Void) {
        field.changed = changed
        if isTyping, !field.isFirstResponder {
            _ = field.becomeFirstResponder()
        } else if !isTyping, field.isFirstResponder {
            field.resignFirstResponder()
            takeKeys()
        }
    }

    override var canBecomeFirstResponder: Bool { isInControl }

    // It takes a real keyboard's keys alone. With none, a menu that opens would bring up the keyboard on screen.
    private let noKeyboard = UIView()
    override var inputView: UIView? { noKeyboard }

    override func resignFirstResponder() -> Bool {
        viewer.letGo()
        return super.resignFirstResponder()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: true, model) { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: false, model) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !HardwareKeys.take(presses, isDown: false, model) { super.pressesCancelled(presses, with: event) }
    }
}

// MARK: - Zoom

extension ScreenCanvasView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard let placing else { return }
        setInset()
        scroll.contentOffset = placing.offset(whileZoomingFrom: scroll.contentOffset, at: scroll.zoomScale)
        placePointer()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportSize()
    }

    // One finger moves the picture where a part of it is out of sight or under a bar. Two then scroll in the machine.
    private var pansPicture: Bool {
        !isInControl || (!isTouching && touch == .direct && placing?.canMove(at: scroll.zoomScale) == true)
    }
}

// MARK: - Fingers and a pointer

extension ScreenCanvasView: UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    private static let fingers = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }

    private func addGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(tappedWithTwo))
        twoFingerTap.numberOfTouchesRequired = 2
        drag.maximumNumberOfTouches = 1
        drag.addTarget(self, action: #selector(dragged))
        twoFingerScroll.minimumNumberOfTouches = 2
        twoFingerScroll.maximumNumberOfTouches = 2
        twoFingerScroll.addTarget(self, action: #selector(scrolled))
        wheel.allowedScrollTypesMask = .all
        wheel.addTarget(self, action: #selector(scrolled))
        hold.minimumPressDuration = 0.4
        hold.addTarget(self, action: #selector(held))
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        for recognizer in [tap, twoFingerTap, drag, twoFingerScroll, hold] {
            recognizer.allowedTouchTypes = Self.fingers
        }
        wheel.allowedTouchTypes = []
        for recognizer in [tap, twoFingerTap, drag, twoFingerScroll, wheel, hold, hover] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        addInteraction(UIPointerInteraction(delegate: self))
    }

    // Without control nothing here does anything, so every finger is the picture's.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard isInControl else { return false }
        takeKeys()
        if recognizer === twoFingerScroll, isTouching { return false }
        return recognizer !== drag || !pansPicture
    }

    // The Mac's pointer is the machine's own while it is over the picture.
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        isInControl && !isTouching ? .hidden() : nil
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        if isDirect {
            viewer.movePointer(to: pixel(under: taps.place(of: tap.location(in: self), at: ScreenClock.seconds)))
        }
        viewer.click(.left)
    }

    @objc private func tappedWithTwo(_ tap: UITapGestureRecognizer) {
        if isDirect { viewer.movePointer(to: pixel(under: tap.location(in: self))) }
        viewer.click(.right)
    }

    @objc private func dragged(_ drag: UIPanGestureRecognizer) {
        if isTouching { return slid(drag) }
        if touch == .direct {
            if drag.state == .began { viewer.movePointer(to: pixel(under: drag.location(in: self))) }
            return scrolled(drag)
        }
        guard drag.state == .began || drag.state == .changed else { return }
        let way = drag.translation(in: self)
        drag.setTranslation(.zero, in: self)
        moveLikeATrackpad(way, speed: hypot(drag.velocity(in: self).x, drag.velocity(in: self).y))
    }

    // It starts where the finger came down, before it moved enough to be a drag.
    private func slid(_ drag: UIPanGestureRecognizer) {
        let (place, way) = (drag.location(in: self), drag.translation(in: self))
        switch drag.state {
        case .began:
            viewer.movePointer(to: pixel(under: CGPoint(x: place.x - way.x, y: place.y - way.y)))
            viewer.setButtons(.left)
            viewer.movePointer(to: pixel(under: place))
        case .changed: viewer.movePointer(to: pixel(under: place))
        default: viewer.setButtons([])
        }
    }

    private func moveLikeATrackpad(_ way: CGPoint, speed: CGFloat) {
        guard let placing else { return }
        viewer.movePointer(by: placing.pointerStep(for: way, speed: speed, at: scroll.zoomScale))
        followPointer()
    }

    @objc private func scrolled(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began || pan.state == .changed else { return steps.end() }
        let step = steps.add(pan.translation(in: self))
        pan.setTranslation(.zero, in: self)
        viewer.scroll(dx: step.dx, dy: step.dy)
    }

    // Held, then moved: a drag in the machine. Held in one place with direct touch: a right click.
    @objc private func held(_ hold: UILongPressGestureRecognizer) {
        let place = hold.location(in: self)
        if isTouching { return pressed(hold, at: place) }
        switch hold.state {
        case .began:
            UIImpactFeedbackGenerator(style: .medium, view: self).impactOccurred(at: place)
            (holdStart, travelled, isDragging) = (place, place, false)
            if touch == .direct {
                viewer.movePointer(to: pixel(under: place))
            } else {
                viewer.setButtons(.left)
                isDragging = true
            }
        case .changed:
            if !isDragging {
                guard hypot(place.x - holdStart.x, place.y - holdStart.y) > 8 else { return }
                viewer.setButtons(.left)
                isDragging = true
            }
            if touch == .direct {
                viewer.movePointer(to: pixel(under: place))
                followPointer()
            } else {
                moveLikeATrackpad(CGPoint(x: place.x - travelled.x, y: place.y - travelled.y), speed: 0)
                travelled = place
            }
        case .ended:
            if isDragging { viewer.setButtons([]) } else { viewer.click(.right) }
        default: viewer.setButtons([])
        }
    }

    private func pressed(_ hold: UILongPressGestureRecognizer, at place: CGPoint) {
        switch hold.state {
        case .began:
            viewer.movePointer(to: pixel(under: place))
            viewer.setButtons(.left)
        case .changed: viewer.movePointer(to: pixel(under: place))
        default: viewer.setButtons([])
        }
    }

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        guard hover.state == .began || hover.state == .changed else { return }
        viewer.movePointer(to: pixel(under: hover.location(in: self)))
    }

    // A mouse or a trackpad presses real buttons.
    private func pointerTouched(_ touch: UITouch, _ event: UIEvent?) {
        guard isInControl else { return }
        if touch.phase == .began { takeKeys() }
        viewer.movePointer(to: pixel(under: touch.location(in: self)), at: touch.timestamp)
        let isUp = touch.phase == .ended || touch.phase == .cancelled
        viewer.setButtons(isUp ? [] : PointerButtons(event?.buttonMask ?? .primary), at: touch.timestamp)
    }
}

extension PointerButtons {
    fileprivate init(_ mask: UIEvent.ButtonMask) {
        self = []
        if mask.contains(.primary) { insert(.left) }
        if mask.contains(.secondary) { insert(.right) }
        for (number, button) in [(3, PointerButtons.middle), (4, .back), (5, .forward)]
        where mask.contains(.button(number)) { insert(button) }
    }
}

// MARK: - Parts

private final class ZoomView: UIScrollView {
    var canPan: () -> Bool = { true }
    var pointerTouched: (UITouch, UIEvent?) -> Void = { _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        delaysContentTouches = false
        decelerationRate = .fast
        minimumZoomScale = 1
        // A pointer's press belongs to the machine.
        let fingers = [UITouch.TouchType.direct, .pencil].map { NSNumber(value: $0.rawValue) }
        panGestureRecognizer.allowedTouchTypes = fingers
        pinchGestureRecognizer?.allowedTouchTypes = fingers
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === panGestureRecognizer, !canPan() { return false }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { take(touches, event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { take(touches, event) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { take(touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { take(touches, event) }

    private func take(_ touches: Set<UITouch>, _ event: UIEvent?) {
        for touch in touches where touch.type == .indirectPointer { pointerTouched(touch, event) }
    }
}

private final class PictureView: UIView {
    let still = UIImageView()
    private var video: CALayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        still.contentMode = .scaleAspectFit
        addSubview(still)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func host(_ video: CALayer) {
        self.video = video
        layer.addSublayer(video)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        still.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video?.frame = bounds
        CATransaction.commit()
    }
}

private final class PointerView: UIImageView {
    // On an iPhone a pointer as small as the picture could not be seen.
    private static let smallest: CGFloat = 20

    var look = ScreenPointer.Look.hidden {
        didSet {
            guard look != oldValue else { return }
            switch look {
            case .own: (image, hot) = (Self.arrow, .zero)
            case .image(let new):
                (image, hot) = (UIImage(data: new.png), CGPoint(x: Int(new.hotX), y: Int(new.hotY)))
            case .hidden, .inPicture: (image, hot) = (nil, .zero)
            }
            isHidden = image == nil
        }
    }
    private var hot = CGPoint.zero

    func place(at point: CGPoint, scale: CGFloat) {
        guard let image, image.size.height > 0 else { return }
        let scale = max(scale, Self.smallest / image.size.height)
        frame = CGRect(
            x: point.x - hot.x * scale, y: point.y - hot.y * scale, width: image.size.width * scale,
            height: image.size.height * scale)
    }

    // White with a black edge, to be seen on any picture.
    private static let arrow: UIImage = {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: 1))
        for (x, y) in [(1, 17), (5, 13.5), (7.8, 19.5), (10.4, 18.3), (7.7, 12.5), (12.8, 12.5)] {
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.close()
        path.lineWidth = 1.2
        path.lineJoinStyle = .round
        return UIGraphicsImageRenderer(size: CGSize(width: 14, height: 21)).image { _ in
            UIColor.white.setFill()
            UIColor.black.setStroke()
            path.fill()
            path.stroke()
        }
    }()
}
