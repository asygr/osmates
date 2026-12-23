import Foundation

public struct PointerImage: Hashable, Sendable {
    // One of `ScreenWire.pointerSlots`.
    public var slot: UInt8
    public var hotX: UInt16
    public var hotY: UInt16
    public var png: Data

    public init(slot: UInt8, hotX: UInt16, hotY: UInt16, png: Data) {
        (self.slot, self.hotX, self.hotY, self.png) = (slot, hotX, hotY, png)
    }
}
