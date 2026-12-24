import OSMatesDomain

// Requests of keys the Mac doesn't know count together, a device's for itself.
final class RemoteRequestRates: Sendable {
    struct Limits: Sendable {
        var strangers = 20
        var device = 50
        var burst = 100
        var underWay = 16
    }

    private struct Bucket {
        var used: Double
        var at: ContinuousClock.Instant
    }

    private let limits: Limits
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let strangers: RateLimit
    private let devices = Shared<[RemoteDeviceID: Bucket]>([:])

    private let underWay = Shared<[RemoteDeviceID: Int]>([:])

    init(limits: Limits = Limits(), clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.limits = limits
        self.clock = clock
        strangers = RateLimit(perSecond: limits.strangers, clock: clock)
    }

    func admit(_ device: RemoteDeviceID?) -> Bool {
        guard let device else { return strangers.admit() }
        let now = clock()
        return devices.withLock { devices in
            let bucket = devices[device] ?? Bucket(used: 0, at: now)
            let used = max(0, bucket.used - (now - bucket.at) / .seconds(1) * Double(limits.device))
            let isAdmitted = used + 1 <= Double(limits.burst)
            devices[device] = Bucket(used: isAdmitted ? used + 1 : used, at: now)
            return isAdmitted
        }
    }

    // False while the device has as many requests under way as it may.
    func enter(_ device: RemoteDeviceID) -> Bool {
        underWay.withLock { underWay in
            guard underWay[device, default: 0] < limits.underWay else { return false }
            underWay[device, default: 0] += 1
            return true
        }
    }

    func leave(_ device: RemoteDeviceID) {
        underWay.withLock { $0[device] = $0[device].flatMap { $0 > 1 ? $0 - 1 : nil } }
    }
}
