// In the machine's pixels, at least one a side.
public struct ScreenDisplay: Hashable, Sendable {
    public var id: UInt8
    public var isPrimary: Bool
    public var width: UInt16
    public var height: UInt16
    public var x: Int32
    public var y: Int32

    public init(id: UInt8, isPrimary: Bool, width: UInt16, height: UInt16, x: Int32 = 0, y: Int32 = 0) {
        (self.id, self.isPrimary, self.width, self.height, self.x, self.y) = (id, isPrimary, width, height, x, y)
    }
}
