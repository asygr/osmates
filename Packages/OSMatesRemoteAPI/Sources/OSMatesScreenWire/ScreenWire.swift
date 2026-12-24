// The numbers of the screen's socket (docs/remote-protocol.md section 5). Vectors/screen.txt has them for every reader.
public enum ScreenWire {
    public static let subprotocol = "v1.screen.osmates.com"

    // A message that ends early or breaks a limit. It closes the socket with `ScreenClose.malformed`.
    public enum Problem: Error, Hashable, Sendable { case malformed }

    // One message, by who reads it.
    public static let largestToViewer = 8 << 20
    public static let largestToHost = 512 << 10
    public static let maximumDisplays = 16
    // The avcC or hvcC record.
    public static let maximumRecord = 64 << 10
    public static let maximumPointerImage = 256 << 10
    // RFC 6716: 1275 bytes for one stream's frame of 20 ms.
    public static let maximumSound = 1275
    public static let maximumClipboard = 256 << 10
    public static let maximumText = 1024
    public static let pointerSlots: ClosedRange<UInt8> = 1...32
    public static let hiddenPointer: UInt8 = 0
    public static let pointerInPicture: UInt8 = 255
    // HID Usage Tables, Keyboard/Keypad page: errors come before these and nothing after them.
    public static let keyUsages: ClosedRange<UInt16> = 0x04...0xE7

    public static let markInterval: Duration = .seconds(10)
    public static let pingInterval: Duration = .seconds(10)
    // The host's, while it sends pictures: its pacer needs the path's length.
    public static let pingIntervalWithPictures: Duration = .milliseconds(500)
    public static let longestSilence: Duration = .seconds(30)

    // Input the machine hasn't taken yet, at the host.
    public static let maximumWaitingInputs = 128
    public static let maximumWaitingBytes = 16 << 10
    // Input the machine's process hasn't read from the one that holds the socket.
    public static let maximumUnreadBytes = 64 << 10
    // What a viewer sends without an answer, which is half of what the host lets wait.
    public static let maximumUnansweredInputs = 64
    public static let maximumUnansweredBytes = 8 << 10

    // A pixel's middle as a fraction of the display's side, which has at least one pixel, in 1/65536.
    public static func place(ofPixel pixel: Int, side: Int) -> UInt16 {
        UInt16(clamping: ((2 * pixel + 1) << 15) / side)
    }

    public static func pixel(at place: UInt16, side: Int) -> Int { (Int(place) * side) >> 16 }
}

// RFC 6455 section 7.4.
public enum ScreenClose: UInt16, CaseIterable, Sendable {
    case done = 1000
    case goingAway = 1001
    case machineStopped = 4000
    case deviceRemoved = 4001
    case malformed = 4002
    case tooManyViewers = 4003
    case silent = 4004
    case inputTooLate = 4005
}
