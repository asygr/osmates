import CoreVideo
import Foundation
import OSMatesApplication
import OSMatesDomain

// The machine's canvas as a viewer's encoder reads it: on the canvas's own queue, so a transfer never reads half a
// frame.
public protocol ViewCanvas: Sendable {
    // Nil before the canvas holds a frame.
    func withCanvas<Result>(_ body: (CVPixelBuffer) throws -> Result) rethrows -> Result?
}

// What the canvas holds after a frame.
public struct CanvasChange: Hashable, Sendable {
    public var epoch: DisplayEpoch
    public var display: ViewPixels
    public var mode: ViewPixels
    public var size: ViewPixels
    // The first frame of an epoch, after a format or a resume: it goes as a key frame.
    public var startsAnew: Bool

    public init(epoch: DisplayEpoch, display: ViewPixels, mode: ViewPixels, size: ViewPixels, startsAnew: Bool) {
        self.epoch = epoch
        self.display = display
        self.mode = mode
        self.size = size
        self.startsAnew = startsAnew
    }
}

// One viewer of a machine's canvas: told of every change, every hold and every resume.
public protocol CanvasViewer: Sendable {
    // The least time between two pictures it takes.
    var interval: Duration { get async }
    // Up to `maximumInFlight`, when it takes no more.
    var inFlight: Int { get async }
    func canvasChanged(_ change: CanvasChange) async
    func held(_ reason: RemoteViewReason) async
    func resumed() async
    // Every 500 ms.
    func tick() async
    func end() async
}

extension CanvasViewer {
    public static var maximumInFlight: Int { 2 }

    var free: Int { get async { Self.maximumInFlight - (await inFlight) } }
}

// A machine's picture, which its viewers share.
public protocol CanvasSource: ViewSource {
    // Makes the viewer on the source's canvas. It calls `freed` when it can take a picture again. The closure this
    // returns ends the viewer.
    func attach(
        _ view: UUID,
        _ make: @Sendable (_ canvas: any ViewCanvas, _ freed: @escaping @Sendable () -> Void) -> any CanvasViewer
    ) async -> @Sendable () async -> Void
}
