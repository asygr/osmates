import OSMatesDomain

// Two listeners as one. osmatesd takes a state as followed once `update` returns, so both have it by then.
public struct ListenerPair: DeviceListening {
    private let first: any DeviceListening
    private let second: any DeviceListening

    public init(_ first: any DeviceListening, _ second: any DeviceListening) {
        self.first = first
        self.second = second
    }

    public func update(_ state: RemoteHelperState) async {
        await first.update(state)
        await second.update(state)
    }

    public func close() async {
        await first.close()
        await second.close()
    }
}
