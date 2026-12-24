import OSMatesDomain

extension DeviceClose {
    // The device protocol closes as done without a refusal, and with 4000 for any.
    init(_ refusal: DeviceRefusal?) {
        self = refusal.map { DeviceClose(code: 4000, reason: $0.message) } ?? .normal
    }
}
