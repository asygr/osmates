import Foundation
import OSMatesApplication
import OSMatesDomain

// One machine's views and the canvas they share: each view's CanvasViewer, ticked every 500 ms, told of every change to
// the canvas, every hold and every resume (ADR-0174 points 8 and 9). Two views share the canvas, so the slower one
// encodes what the canvas holds when it has a reservation free.
actor ViewHub {
    static let tick = Duration.milliseconds(500)

    private struct Attached {
        let viewer: any CanvasViewer
        let ticking: Task<Void, Never>
    }

    let canvas: ViewCanvasBuffer
    private let interval: Duration
    private let encoder: ViewStream.MakeEncoder
    // A reservation came free in a view, which may let the source give the guest a credit.
    private let freed: @Sendable () -> Void
    private var views: [UUID: Attached] = [:]
    // What each view was last told, so a view that opens late starts from the canvas as it is.
    private(set) var change: CanvasChange?
    private(set) var held: RemoteViewReason?

    init(
        canvas: ViewCanvasBuffer, interval: Duration, encoder: @escaping ViewStream.MakeEncoder,
        freed: @escaping @Sendable () -> Void
    ) {
        self.canvas = canvas
        self.interval = interval
        self.encoder = encoder
        self.freed = freed
    }

    var isEmpty: Bool { views.isEmpty }

    func attach(_ view: UUID, write: @escaping @Sendable (ViewMessage) -> Void) async -> ViewStream {
        let stream = ViewStream(canvas: canvas, interval: interval, encoder: encoder, write: write, freed: freed)
        await attach(view, stream)
        return stream
    }

    func attach(
        _ view: UUID, _ make: @Sendable (any ViewCanvas, @escaping @Sendable () -> Void) -> any CanvasViewer
    ) async {
        await attach(view, make(canvas, freed))
    }

    private func attach(_ view: UUID, _ viewer: any CanvasViewer) async {
        let ticking = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                await viewer.tick()
            }
        }
        views[view] = Attached(viewer: viewer, ticking: ticking)
        if let held {
            await viewer.held(held)
        } else if var change {
            change.startsAnew = true
            await viewer.canvasChanged(change)
        }
    }

    func detach(_ view: UUID) async {
        guard let attached = views.removeValue(forKey: view) else { return }
        attached.ticking.cancel()
        await attached.viewer.end()
    }

    func changed(_ change: CanvasChange) async {
        self.change = change
        let resumes = held != nil
        held = nil
        for attached in views.values {
            if resumes {
                await attached.viewer.resumed()
            }
            await attached.viewer.canvasChanged(change)
        }
    }

    func hold(_ reason: RemoteViewReason) async {
        guard held != reason else { return }
        held = reason
        for attached in views.values {
            await attached.viewer.held(reason)
        }
    }

    // The fastest viewer's, or the source's own.
    var fastest: Duration {
        get async {
            var least = interval
            for attached in views.values { least = min(least, await attached.viewer.interval) }
            return least
        }
    }

    // The most frames any one view could take now: 2 less what it has in flight.
    func freeReservations() async -> Int {
        var most = 0
        for attached in views.values {
            most = max(most, ViewLedger.maximumInFlight - (await attached.viewer.inFlight))
        }
        return most
    }
}

// A view's side of the hub: the viewer's acknowledgments to its stream, and its end.
struct HubPicture: ViewPicture {
    let view: UUID
    let hub: ViewHub
    let stream: ViewStream
    let ended: @Sendable () async -> Void

    func received(_ message: ViewMessage) async throws {
        try await stream.received(message)
    }

    func end() async {
        await hub.detach(view)
        await ended()
    }
}
