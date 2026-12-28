import CoreGraphics
import Foundation
import OSMatesGPU
import OSMatesTesting
import Testing

@testable import OSMatesHypervisor

// Framebuffers in the guest's own pages, which SET_SCANOUT_BLOB gives a format, as Linux's driver sets them up on a
// GPU without a renderer (VIRTIO 1.3, 5.7.6.8; ADR-0296).
@Suite(.timeLimit(.minutes(1))) struct VirtioGPUBlobTests {
    static let ok: UInt32 = 0x1100
    static let unspecified: UInt32 = 0x1200
    static let outOfMemory: UInt32 = 0x1201
    static let invalidScanout: UInt32 = 0x1202
    static let invalidResource: UInt32 = 0x1203
    static let invalidParameter: UInt32 = 0x1205
    static let rgba: UInt32 = 67

    static let red: [UInt8] = [255, 0, 0]
    static let green: [UInt8] = [0, 255, 0]
    static let blue: [UInt8] = [0, 0, 255]
    static let black: [UInt8] = [0, 0, 0]

    let driver = VirtioDriver()
    let gpu: VirtioGPU

    init() { self.init(limits: .standard) }

    init(limits: GPULimits) {
        gpu = Self.device(on: driver, limits: limits)
        driver.attach(gpu)
        driver.start(
            features: VirtioPCIFunction.version1 | VirtioGPU.edidFeature | VirtioGPU.blobFeature,
            queueSizes: [16, 16])
    }

    static func device(on driver: VirtioDriver, blobs: Bool = true, limits: GPULimits = .standard) -> VirtioGPU {
        let sender = driver.interruptSender
        return VirtioGPU(
            memory: driver.memory, width: 1280, height: 800, blobs: blobs, limits: limits,
            interruptLine: sender.line, sendMessage: sender.message)
    }

    func send(_ request: [UInt8], to gpu: VirtioGPU? = nil) -> UInt32 {
        VirtioGPURequests.type(
            of: Data(VirtioGPUTests.commands([request], responseLength: 24, on: driver, gpu ?? self.gpu)[0]))
    }

    func entries(_ pieces: [(UInt64, Int)]) -> [UInt8] {
        pieces.flatMap { AML.bytes($0.0) + AML.bytes(UInt32($0.1)) + AML.bytes(UInt32(0)) }
    }

    func create(
        _ id: UInt32, size: UInt64, _ pieces: [(UInt64, Int)], memory: UInt32 = 1, flags: UInt32 = 2
    ) -> UInt32 {
        send(
            VirtioGPURequests.header(0x010C) + VirtioGPURequests.words(id, memory, flags, UInt32(pieces.count))
                + VirtioGPURequests.bytes(UInt64(0)) + VirtioGPURequests.bytes(size) + entries(pieces))
    }

    func show(
        _ id: UInt32, _ x: UInt32 = 0, _ y: UInt32 = 0, _ width: UInt32 = 4, _ height: UInt32 = 2,
        of framebuffer: (width: UInt32, height: UInt32) = (4, 2), format: UInt32 = VirtioGPUBlobTests.rgba,
        stride: UInt32 = 16, offset: UInt32 = 0, scanout: UInt32 = 0
    ) -> UInt32 {
        send(
            VirtioGPURequests.header(0x010D) + VirtioGPURequests.words(x, y, width, height, scanout, id)
                + VirtioGPURequests.words(framebuffer.width, framebuffer.height, format, 0, stride, 0, 0, 0)
                + VirtioGPURequests.words(offset, 0, 0, 0))
    }

    func flush(_ id: UInt32, _ x: UInt32 = 0, _ y: UInt32 = 0, _ width: UInt32 = 4, _ height: UInt32 = 2) -> UInt32 {
        send(VirtioGPURequests.header(0x0104) + VirtioGPURequests.words(x, y, width, height, id, 0))
    }

    func attach(_ id: UInt32, _ pieces: [(UInt64, Int)]) -> UInt32 {
        send(VirtioGPURequests.header(0x0106) + VirtioGPURequests.words(id, UInt32(pieces.count)) + entries(pieces))
    }

    func detach(_ id: UInt32) -> UInt32 {
        send(VirtioGPURequests.header(0x0107) + VirtioGPURequests.words(id, 0))
    }

    // Pixels of 4 bytes with the last one 9, which no scanout shows.
    func fill(_ address: UInt64, _ colors: [[UInt8]]) {
        driver.memory.write(Data(colors.flatMap { $0 + [9] }), at: address)
    }

    func colors(_ gpu: VirtioGPU? = nil) throws -> [[UInt8]] {
        let pixels = VirtioGPUTests.pixels(of: try #require((gpu ?? self.gpu).image()))
        return stride(from: 0, to: pixels.count, by: 4).map { Array(pixels[$0..<$0 + 3]) }
    }

    // MARK: - Pictures

    @Test(arguments: [UInt32(67), 134, 2, 1])
    func showsTheBytesInTheFormatTheScanoutNames(format: UInt32) throws {
        let isRedFirst = format == 67 || format == 134
        let (first, last) = isRedFirst ? (Self.red, Self.blue) : (Self.blue, Self.red)
        let page = driver.allocate(32)
        fill(page, [Self.red, Self.green, Self.blue, Self.black] + Array(repeating: Self.black, count: 4))
        #expect(create(1, size: 32, [(page, 32)]) == Self.ok)
        #expect(show(1, format: format) == Self.ok)
        #expect(flush(1) == Self.ok)
        #expect(try Array(colors().prefix(4)) == [first, Self.green, last, Self.black])
        #expect(gpu.isDrawn)
    }

    // Rows of 6 pixels, a rectangle inside them, and pages that split a pixel's row in two.
    @Test func readsRowsAcrossScatteredPages() throws {
        let (one, two) = (driver.allocate(32), driver.allocate(40))
        let (n, r, g, b) = (Self.black, Self.red, Self.green, Self.blue)
        fill(one, [n, n, n, n, n, n, n, r])
        fill(two, [g, n, n, n, n, b, r, n, n, n])
        #expect(create(1, size: 72, [(one, 32), (two, 40)]) == Self.ok)
        #expect(show(1, 1, 1, 2, 2, of: (6, 3), stride: 24) == Self.ok)
        #expect(try colors() == [r, g, b, r])
        #expect(show(1, 0, 0, 2, 2, of: (6, 2), stride: 24, offset: 28) == Self.ok)
        #expect(flush(1, 0, 0, 6, 2) == Self.ok)
        #expect(try colors() == [r, g, b, r], "an offset does what a place in the framebuffer does")
    }

    // What the guest draws after a flush stays unseen until its next one, whose rectangle is all that changes.
    @Test func aFlushTakesItsRectangleAndAFlipTheWholePicture() throws {
        let (first, second) = (driver.allocate(32), driver.allocate(32))
        fill(first, Array(repeating: Self.red, count: 8))
        fill(second, Array(repeating: Self.blue, count: 8))
        #expect(create(1, size: 32, [(first, 32)]) == Self.ok && create(2, size: 32, [(second, 32)]) == Self.ok)
        #expect(show(1) == Self.ok && flush(1) == Self.ok)

        fill(first, Array(repeating: Self.green, count: 8))
        #expect(try colors() == Array(repeating: Self.red, count: 8))
        #expect(flush(1, 2, 1, 2, 1) == Self.ok)
        #expect(try colors() == Array(repeating: Self.red, count: 6) + [Self.green, Self.green])

        #expect(show(2) == Self.ok)
        #expect(try colors() == Array(repeating: Self.red, count: 6) + [Self.green, Self.green])
        #expect(gpu.isDrawn, "a flip leaves the last picture on the display")
        #expect(flush(2, 0, 0, 1, 1) == Self.ok)
        #expect(try colors() == Array(repeating: Self.blue, count: 8))
    }

    // Linux sends a transfer for each framebuffer the CPU draws, a blob too.
    @Test func aTransferOfABlobDoesNothing() throws {
        let page = driver.allocate(32)
        fill(page, Array(repeating: Self.red, count: 8))
        #expect(create(1, size: 32, [(page, 32)]) == Self.ok && show(1) == Self.ok)
        fill(page, Array(repeating: Self.green, count: 8))
        #expect(
            send(VirtioGPURequests.header(0x0105) + VirtioGPURequests.words(0, 0, 4, 2, 0, 0, 1, 0)) == Self.ok)
        #expect(try colors() == Array(repeating: Self.red, count: 8))
    }

    @Test func goesOffWithItsResource() {
        let page = driver.allocate(32)
        #expect(create(1, size: 32, [(page, 32)]) == Self.ok && show(1) == Self.ok)
        #expect(show(0) == Self.ok)
        #expect(gpu.image() == nil)
        #expect(show(1) == Self.ok && gpu.image() != nil)
        #expect(send(VirtioGPURequests.header(0x0102) + VirtioGPURequests.words(1, 0)) == Self.ok)
        #expect(gpu.image() == nil && flush(1) == Self.invalidResource)
    }

    @Test func aCursorInABlobIsBGRA() throws {
        let length = 64 * 64 * 4
        let page = driver.allocate(length)
        driver.memory.write(Data([0, 0, 255, 255]), at: page)
        #expect(create(2, size: UInt64(length), [(page, length)]) == Self.ok)
        driver.post(
            on: 1,
            readable: [
                driver.buffer(
                    VirtioGPURequests.header(0x0300) + VirtioGPURequests.words(0, 1, 0, 0, 2, 0, 0, 0))
            ], writable: [])
        driver.notify(1)
        gpu.finishWork()
        let screen = driver.allocate(32)
        #expect(create(1, size: 32, [(screen, 32)]) == Self.ok && show(1) == Self.ok)
        #expect(try Array(colors().prefix(3)) == [Self.black, Self.red, Self.black])
    }

    // MARK: - Refusals

    @Test func refusesBlobsItCannotHold() {
        let page = driver.allocate(64)
        #expect(create(0, size: 32, [(page, 32)]) == Self.invalidResource)
        #expect(create(1, size: 32, [(page, 32)], memory: 2) == Self.invalidParameter, "memory of a renderer")
        #expect(create(1, size: 32, [(page, 32)], memory: 3) == Self.invalidParameter)
        #expect(create(1, size: 32, [(page, 32)], memory: 0) == Self.invalidParameter)
        #expect(create(1, size: 32, [(page, 32)], flags: 8) == Self.invalidParameter)
        #expect(create(1, size: 0, [(page, 32)]) == Self.invalidParameter)
        #expect(create(1, size: 33, [(page, 32)]) == Self.invalidParameter, "fewer pages than its size")
        #expect(create(1, size: 32, []) == Self.invalidParameter)
        #expect(create(1, size: .max, [(page, 32)]) == Self.invalidParameter)
        let end = VirtioDriver.base + UInt64(VirtioDriver.memorySize)
        #expect(create(1, size: 32, [(end - 16, 32)]) == Self.invalidParameter, "past the guest's memory")
        #expect(create(1, size: 32, [(.max - 8, 32)]) == Self.invalidParameter)
        #expect(create(1, size: 32, [(page, 32)]) == Self.ok)
        #expect(create(1, size: 32, [(page, 32)]) == Self.invalidResource, "taken")
        #expect(
            send(VirtioGPURequests.header(0x0101) + VirtioGPURequests.words(1, 2, 4, 2)) == Self.invalidResource)
        #expect(
            send(VirtioGPURequests.header(0x0103) + VirtioGPURequests.words(0, 0, 1, 1, 0, 1))
                == Self.invalidParameter, "SET_SCANOUT names no format")
    }

    @Test func refusesFramebuffersOutsideTheBlob() {
        let page = driver.allocate(64)
        #expect(create(1, size: 32, [(page, 64)]) == Self.ok)
        #expect(show(7) == Self.invalidResource)
        #expect(show(1, scanout: 1) == Self.invalidScanout)
        #expect(show(1, format: 0) == Self.invalidParameter)
        #expect(show(1, format: 5) == Self.invalidParameter)
        #expect(show(1, stride: 15) == Self.invalidParameter)
        #expect(show(1, stride: 20) == Self.invalidParameter, "its last row ends past the blob, if not its pages")
        #expect(show(1, stride: .max) == Self.invalidParameter)
        #expect(show(1, offset: 4) == Self.invalidParameter)
        #expect(show(1, offset: .max) == Self.invalidParameter)
        #expect(show(1, 1, 0) == Self.invalidParameter, "outside its framebuffer")
        #expect(show(1, .max, .max) == Self.invalidParameter)
        #expect(show(1, 0, 0, 0, 0) == Self.invalidParameter)
        #expect(
            show(1, 0, 0, .max, .max, of: (.max, .max), stride: .max) == Self.invalidParameter)
        #expect(gpu.image() == nil)
        #expect(send(VirtioGPURequests.header(0x0101) + VirtioGPURequests.words(2, 2, 4, 2)) == Self.ok)
        #expect(show(2) == Self.invalidParameter, "a resource that is no blob")
        #expect(show(1) == Self.ok)
    }

    // Linux lets go of a blob's pages while another driver moves them, and gives new ones.
    @Test func followsPagesTheGuestChanges() throws {
        let (old, new) = (driver.allocate(32), driver.allocate(32))
        fill(old, Array(repeating: Self.red, count: 8))
        fill(new, Array(repeating: Self.blue, count: 8))
        #expect(create(1, size: 32, [(old, 32)]) == Self.ok && show(1) == Self.ok)
        #expect(attach(1, [(new, 32)]) == Self.unspecified, "it has pages")
        #expect(detach(1) == Self.ok)
        #expect(flush(1) == Self.unspecified && show(1) == Self.unspecified)
        #expect(try colors() == Array(repeating: Self.red, count: 8), "the last picture stays")
        #expect(attach(1, [(new, 16)]) == Self.invalidParameter, "fewer pages than its size")
        #expect(attach(1, [(.max - 16, 32)]) == Self.invalidParameter)
        #expect(flush(1) == Self.unspecified)
        #expect(attach(1, [(new, 32)]) == Self.ok && flush(1) == Self.ok)
        #expect(try colors() == Array(repeating: Self.blue, count: 8))
    }

    // Not taken, or claimed of a device that never offered it.
    @Test(arguments: [true, false]) func aDriverWithoutTheFeatureGetsNoBlobs(offered: Bool) {
        let driver = VirtioDriver()
        let gpu = Self.device(on: driver, blobs: offered)
        driver.attach(gpu)
        #expect((driver.offeredFeatures & VirtioGPU.blobFeature != 0) == offered)
        driver.start(
            features: VirtioPCIFunction.version1 | VirtioGPU.edidFeature | (offered ? 0 : VirtioGPU.blobFeature),
            queueSizes: [16, 16])
        let page = driver.allocate(32)
        let request =
            VirtioGPURequests.header(0x010C) + VirtioGPURequests.words(1, 1, 2, 1)
            + VirtioGPURequests.bytes(UInt64(0)) + VirtioGPURequests.bytes(UInt64(32)) + entries([(page, 32)])
        let answer = VirtioGPUTests.commands([request], responseLength: 24, on: driver, gpu)[0]
        #expect(VirtioGPURequests.type(of: Data(answer)) == Self.unspecified)
    }

    // MARK: - Saved state

    @Test func aBlobOnTheDisplayComesBack() throws {
        let (first, second) = (driver.allocate(32), driver.allocate(32))
        fill(first, Array(repeating: Self.red, count: 8))
        fill(second, Array(repeating: Self.blue, count: 8))
        #expect(create(1, size: 32, [(first, 32)]) == Self.ok && create(2, size: 32, [(second, 32)]) == Self.ok)
        #expect(show(1) == Self.ok && flush(1) == Self.ok && show(2) == Self.ok)
        gpu.quiesce()
        let saved = gpu.capture()

        let restored = Self.device(on: driver)
        try restored.restore(saved)
        #expect(restored.capture() == saved)
        #expect(try colors(restored) == Array(repeating: Self.red, count: 8), "saved between a flip and its flush")
        driver.takeUp(restored)
        restored.resume()
        let answer = send(
            VirtioGPURequests.header(0x0104) + VirtioGPURequests.words(0, 0, 1, 1, 2, 0), to: restored)
        #expect(answer == Self.ok)
        #expect(try colors(restored) == Array(repeating: Self.blue, count: 8))
    }

    @Test func countsBlobsAndResourcesAgainstTheSameLimits() {
        var limits = GPULimits.standard
        limits.resources = 3
        limits.backingEntries = 4
        let guest = Self(limits: limits)
        let page = guest.driver.allocate(32)
        let halves = [(page, 16), (page + 16, 16)]
        func resource(_ id: UInt32) -> UInt32 {
            guest.send(VirtioGPURequests.header(0x0101) + VirtioGPURequests.words(id, 2, 1, 1))
        }
        #expect(guest.create(1, size: 32, halves) == Self.ok)
        #expect(resource(2) == Self.ok && guest.attach(2, [(page, 16)]) == Self.ok)
        #expect(guest.create(3, size: 32, halves) == Self.outOfMemory, "one entry too many")
        #expect(guest.create(3, size: 16, [(page, 16)]) == Self.ok)
        #expect(guest.create(4, size: 16, [(page, 16)]) == Self.outOfMemory, "a resource too many")
        #expect(resource(4) == Self.outOfMemory)
        #expect(guest.detach(2) == Self.ok)
        #expect(guest.attach(2, halves) == Self.outOfMemory)
        #expect(guest.attach(2, [(page, 16)]) == Self.ok)
    }

    @Test func refusesASavedBlobItCannotHave() throws {
        let page = driver.allocate(32)
        #expect(create(1, size: 32, [(page, 32)]) == Self.ok && show(1) == Self.ok)
        gpu.quiesce()
        guard case .gpu(let saved) = gpu.capture() else {
            Issue.record("not the GPU's state")
            return
        }
        #expect(throws: HypervisorError.self, "a GPU without blobs") {
            try Self.device(on: driver, blobs: false).restore(.gpu(saved))
        }
        let changes: [(inout VirtioGPU.SavedState) -> Void] = [
            { $0.resources[0].blob = 0 },
            { $0.resources[0].blob = 33 },
            { $0.resources[0].blob = 16 },
            { $0.resources[0].blob = nil },
            { $0.resources[0].pixels = Data(count: 4) },
            { $0.resources[0].backing?[0].address = .max },
            { $0.scanouts[0].framebuffer = nil },
            { $0.scanouts[0].framebuffer?.offset = 1 },
            { $0.scanouts[0].framebuffer?.offset = -1 },
            { $0.scanouts[0].framebuffer?.offset = .max },
            { $0.scanouts[0].framebuffer?.stride = 17 },
            { $0.scanouts[0].framebuffer?.stride = 0 },
            { $0.scanouts[0].framebuffer?.stride = .max },
            { $0.scanouts[0].framebuffer?.picture.height = 1 },
            { $0.scanouts[0].framebuffer?.picture.pixels = Data() },
            { $0.scanouts[0].framebuffer?.picture.format = 0 },
            { $0.scanouts[0].framebuffer?.picture.blob = 32 },
            { $0.scanouts[0].rectangle?.width = .max },
            { $0.scanouts[0].rectangle?.x = .max },
            { $0.scanouts[0].rectangle?.y = -1 },
        ]
        for (index, change) in changes.enumerated() {
            var changed = saved
            change(&changed)
            #expect(throws: HypervisorError.self, "change \(index)") {
                try Self.device(on: driver).restore(.gpu(changed))
            }
        }
    }
}
