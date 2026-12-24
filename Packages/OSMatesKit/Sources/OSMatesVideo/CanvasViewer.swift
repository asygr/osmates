import Foundation
import OSMatesDomain

// One viewer of a machine's canvas, whichever protocol it speaks: told of every change, every hold and every resume.
public protocol CanvasViewer: Sendable {
    // The least time between two pictures it takes.
    var interval: Duration { get async }
    // The pictures it takes no more of, up to `ViewLedger.maximumInFlight`.
    var inFlight: Int { get async }
    func canvasChanged(_ change: CanvasChange) async
    func held(_ reason: RemoteViewReason) async
    func resumed() async
    // Every 500 ms.
    func tick() async
    func end() async
}

// A machine's picture that viewers of any protocol share, beside the `ViewSource` a paired Mac's views open.
public protocol CanvasSource: Sendable {
    // Makes the viewer on the source's canvas. It calls `freed` when it can take a picture again. The closure this
    // returns ends the viewer.
    func attach(
        _ view: UUID,
        _ make: @Sendable (_ canvas: any ViewCanvas, _ freed: @escaping @Sendable () -> Void) -> any CanvasViewer
    ) async -> @Sendable () async -> Void
}
