import Foundation
import OSMatesDomain

// A viewer's screen, sound and input in the worker, which speak the screen's socket (docs/remote-protocol.md section
// 5.1) over `channel`. The runner opens one, says what changed, and ends it.
public protocol ScreenHosting: Sendable {
    func open(
        _ view: UUID, source: any ViewSource, sound: (any MachineSoundFeed)?, channel: any ViewChannel,
        machine: any ScreenMachine
    ) async throws -> any MachineScreen
}

public protocol MachineScreen: Sendable {
    // Closed first at the view's end, so nothing of it reaches the machine afterwards.
    var gate: ViewInputGate { get }
    // The machine paused or runs again, or an agent took it or let it go.
    func machineChanged() async
    // Tells the viewer why, where the socket still takes it. Only the first end counts.
    func end(_ end: RemoteViewEnd) async
}

// The machine as a screen shows it, read again before each input.
public struct ScreenState: Hashable, Sendable {
    public struct Display: Hashable, Sendable {
        public var index: Int
        public var width: Int
        public var height: Int
        public var frame: FrameID
        // Between two sizes, where no press can be aimed.
        public var isResizing: Bool

        public init(index: Int, width: Int, height: Int, frame: FrameID, isResizing: Bool = false) {
            self.index = index
            self.width = width
            self.height = height
            self.frame = frame
            self.isResizing = isResizing
        }
    }

    public var displays: [Display]
    // The machine runs and no agent uses it.
    public var takesInput: Bool
    // The machine has a mouse whose motion no display's edge ends.
    public var takesRelativePointer: Bool
    // The least of a notch its guest scrolls by.
    public var scrollStep: Double
    // The guest's pointer is in the picture.
    public var showsPointer: Bool

    public init(
        displays: [Display], takesInput: Bool, takesRelativePointer: Bool = false, scrollStep: Double = 1,
        showsPointer: Bool = false
    ) {
        self.displays = displays
        self.takesInput = takesInput
        self.takesRelativePointer = takesRelativePointer
        self.scrollStep = scrollStep
        self.showsPointer = showsPointer
    }
}

// One step of a viewer's input.
public enum ScreenStep: Hashable, Sendable {
    // With the frame whose display its point is on; the machine refuses it once that display has another size.
    case action(InputAction, on: FrameID?)
    case mouse(MouseReport)
}

// The runner as a screen sees it.
public protocol ScreenMachine: AnyObject, Sendable {
    func screenState() async -> ScreenState
    // Once the machine took it or left it out; false when its time had passed.
    func take(_ step: ScreenStep, of view: UUID, before deadline: InputDeadline) async -> Bool
    // The viewer's socket is up.
    func screenOpened(_ view: UUID) async
    // The screen ended by itself, or the viewer left.
    func screenEnded(_ view: UUID, _ end: RemoteViewEnd) async
}

// What a machine plays, whoever hears it: 48 kHz stereo, interleaved 16-bit samples, little-endian. A listener is called
// on the thread that serves the guest's sound card and must not wait.
public protocol MachineSoundFeed: Sendable {
    func listen(_ listener: UUID, _ take: @escaping @Sendable (Data) -> Void)
    func leave(_ listener: UUID)
}
