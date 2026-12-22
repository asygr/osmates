import OSMatesRemoteAPI

// The operations this Mac has. Another one answers `noSuchOperation`.
struct RemoteOperations: UnimplementedOperations {
    func getHello(_ input: Operations.GetHello.Input) async throws -> Operations.GetHello.Output {
        .ok(.init(body: .json(.init(apiVersions: [1], isPaired: RemoteCaller.current?.device != nil))))
    }
}
