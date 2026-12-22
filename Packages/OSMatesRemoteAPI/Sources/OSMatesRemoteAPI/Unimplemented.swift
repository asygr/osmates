// A server that conforms to this declares only the operations it has: the generated half throws for the others.
public protocol UnimplementedOperations: APIProtocol {}

public struct Unimplemented: Error {
    public var operation: String

    public init(operation: String) {
        self.operation = operation
    }
}
