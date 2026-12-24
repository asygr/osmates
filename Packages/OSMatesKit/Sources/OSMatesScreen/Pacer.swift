// When the next picture may be encoded, and at what bit rate. The path is a pipe with one queue: a frame's service at
// the bottleneck begins when the frame before it has left, or when it gets there. So each acknowledgment measures the
// path's capacity, a lone frame as well as a train of them, and no probing traffic is needed. Times are in seconds.
struct Pacer {
    struct Limits: Sendable {
        var minimumRate = 500_000.0
        var maximumRate = 20_000_000.0
        var startCapacity = 5_000_000.0
        // Below it a page would wait minutes, whatever the viewer says of the path.
        var minimumCapacity = 50_000.0
        // What the encoder gets of the capacity; the rest drains what a large frame left.
        var share = 0.8
        // How long a new frame may wait behind older ones. Its own encoding takes about as long.
        var queueBudget = 0.010
        var maximumInFlight = 16
    }

    struct Sent {
        let sequence: UInt32
        let bytes: Int
        let at: Double
    }

    let limits: Limits
    private(set) var capacity: Double
    private var roundTrips: [(at: Double, value: Double)] = []
    private var inFlight: [Sent] = []
    private var lastDone = -Double.infinity

    init(_ limits: Limits = Limits()) {
        self.limits = limits
        capacity = limits.startCapacity
    }

    var count: Int { inFlight.count }
    var roundTrip: Double { roundTrips.lazy.map(\.value).min() ?? 0.05 }
    var encoderRate: Double { min(limits.maximumRate, max(limits.minimumRate, limits.share * capacity)) }

    // A WebSocket ping's round trip, or a frame's.
    mutating func measured(roundTrip: Double, at now: Double) {
        roundTrips.removeAll { now - $0.at > 10 }
        roundTrips.append((now, roundTrip))
    }

    mutating func sent(_ sequence: UInt32, bytes: Int, at now: Double) {
        inFlight.append(Sent(sequence: sequence, bytes: bytes, at: now))
    }

    // `held`: how long the viewer had the frame before it answered, as RTCP's delay since last SR. False for any but
    // the oldest frame without an answer.
    mutating func done(_ sequence: UInt32, held: Double, at now: Double) -> Bool {
        guard let first = inFlight.first, first.sequence == sequence else { return false }
        inFlight.removeFirst()
        let arrived = max(first.at, now - held)
        measured(roundTrip: arrived - first.at, at: now)
        let start = max(lastDone, first.at + roundTrip)
        let lastArrived = lastDone
        lastDone = max(lastDone, arrived)
        guard first.bytes >= 4096 else { return true }
        // A lone frame's start is known to a few milliseconds and any arrival to one, so a small frame only bounds the
        // capacity, and an estimate within the bounds stands.
        let doubt = start > lastArrived ? 0.003 : 0.001
        let service = arrived - start
        let bits = Double(first.bytes) * 8
        let least = bits / (max(service, 0) + doubt)
        let most = service > doubt ? bits / (service - doubt) : 1e9
        let sample = min(max(capacity, least), most)
        // The harmonic mean, so a stall weighs what it cost.
        let weight = min(0.5, Double(first.bytes) / 65_536)
        capacity = max(limits.minimumCapacity, 1 / ((1 - weight) / capacity + weight / sample))
        return true
    }

    // Seconds until a new frame may start: 0 for now.
    func wait(at now: Double) -> Double {
        guard let oldest = inFlight.first else { return 0 }
        guard inFlight.count < limits.maximumInFlight else { return .infinity }
        let roundTrip = roundTrip
        var done = lastDone
        for sent in inFlight {
            done = max(done, sent.at + roundTrip) + Double(sent.bytes) * 8 / capacity
            if sent.sequence == oldest.sequence { done = max(done, now) }
        }
        return max(0, done - (now + roundTrip) - limits.queueBudget)
    }
}
