public struct ViewRequest: Hashable, Sendable {
    public struct Display: Hashable, Sendable {
        public var id: UInt8
        // The most pixels the viewer shows of it, at least one a side.
        public var width: UInt16
        public var height: UInt16

        public init(id: UInt8, width: UInt16, height: UInt16) {
            (self.id, self.width, self.height) = (id, width, height)
        }
    }

    public var codecs: VideoCodecs
    // At least 1.
    public var frameRate: UInt8
    public var wantsSound: Bool
    // None pauses the view.
    public var displays: [Display]

    public init(codecs: VideoCodecs, frameRate: UInt8, wantsSound: Bool, displays: [Display]) {
        (self.codecs, self.frameRate, self.wantsSound, self.displays) = (codecs, frameRate, wantsSound, displays)
    }
}
