import CoreVideo
import Dispatch
import Foundation
import OSMatesDomain
import OSMatesScreenWire
import OSMatesVideo
import os

// One display's canvas to frames: which picture to encode and when, how coarse, and when again. Pictures are left out
// before they are encoded and never after, and one that stays is sharpened until it is good and then costs nothing.
actor PictureSender: CanvasViewer {
    typealias MakeEncoder =
        @Sendable (PictureEncoderSettings, _ bitRate: Double, _ frameRate: Double) throws -> any PictureEncoder

    enum Output: Sendable {
        // Nil while there is a picture.
        case picture(NoPicture?)
        case configuration(VideoConfiguration)
        // With the display's size in the picture.
        case frame(VideoFrame, of: ViewPixels)
        // The viewer answered a frame it didn't get, or out of order.
        case broken
    }

    // What the session tells it, in order and without waiting for it.
    enum Event: Sendable {
        case view(ViewRequest)
        case done(display: UInt8, sequence: UInt32, held: Double, at: Double)
        case keyFrame
        case roundTrip(Double)
    }

    struct Timing: Sendable {
        var fastest = 60.0
        // A frame that would hold the link longer is thrown away and made again as a coarse key frame.
        var longestFrame = 0.25
        // A viewer can ask for either at any rate, and both make a frame many times the usual one.
        var betweenKeyFrames = 0.25
        var betweenEncoders = 0.2
        var encoderLimit: DispatchTimeInterval = .seconds(5)
        // A session that took a picture and gave nothing for so long is replaced.
        var longestEncode = 2.0
        // A picture that stayed for so many frames is sharpened.
        var stays = 3.0
    }

    static let maximumPixels = 5_184_000
    static let longestSide = 4096
    // Of the time between two pictures, as the machine's own come a little unevenly.
    private static let leastInterval = 0.9
    private static let timers = DispatchQueue(label: "com.osmates.screen-timers", qos: .userInteractive)
    private static let logger = Logger(subsystem: "com.osmates.OSMates", category: "remote-view")

    static let hardwareEncoder: MakeEncoder = { settings, bitRate, frameRate in
        try ScreenEncoder(settings, bitRate: bitRate, frameRate: frameRate)
    }

    private struct Job {
        var number: UInt64
        var configuration: UInt8
        var change: CanvasChange
        var takenAt: Double
        var isKey: Bool
        var isRefinement: Bool
        var pieces: PictureChange.Pieces
        var quantizerBefore: Int
    }

    // Its own, so a picture's work holds no thread of the cooperative pool and waits for none.
    private let queue = DispatchSerialQueue(label: "com.osmates.screen-pictures", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let display: UInt8
    private let started: Double
    private let canvas: any ViewCanvas
    private let freed: @Sendable () -> Void
    private let makeEncoder: MakeEncoder
    private let timing: Timing
    private let output: @Sendable ([Output]) async -> Void
    private nonisolated let events: AsyncStream<Event>.Continuation

    private var pacer = Pacer()
    private var quantizer = Quantizer()
    private var pieces = PictureChange()

    private var view: ViewRequest?
    private var hold: RemoteViewReason?
    private var encoderFailed = false
    private var saidReason: NoPicture??

    private var change: CanvasChange?
    private var changedAt = 0.0
    // The canvas changed since the last picture was taken from it.
    private var isFresh = false
    // The last picture taken, which a sharper frame is made of.
    private var picture: (buffer: CVPixelBuffer, change: CanvasChange, takenAt: Double)?

    private var encoder: (any PictureEncoder)?
    private var configuration: UInt8 = 0
    private var isConfigured = false
    private var bitRate = 0.0
    private var making: UInt64?
    private var attempts: UInt64 = 0
    // After a failure the next try waits for a tick.
    private var waitsForTick = false
    private var madeAt = -Double.infinity

    private var sequence: UInt32 = 0
    private var needsKey = true
    private var lastKeyAt = -Double.infinity
    // When the last frame could have begun on a free path. Counted from when it did, one wait for the path would hold up
    // every picture after it too.
    private var lastDue = -Double.infinity
    // The job under way, of all so far.
    private var encoding: (number: UInt64, since: Double)?
    private var jobs: UInt64 = 0
    private var isRemade = false
    private var retry: DispatchWorkItem?
    private var ended = false

    init(
        display: UInt8, started: Double, canvas: any ViewCanvas, timing: Timing = Timing(),
        encoder makeEncoder: @escaping MakeEncoder = PictureSender.hardwareEncoder,
        freed: @escaping @Sendable () -> Void = {}, output: @escaping @Sendable ([Output]) async -> Void
    ) {
        (self.display, self.started, self.canvas, self.timing) = (display, started, canvas, timing)
        (self.makeEncoder, self.freed, self.output) = (makeEncoder, freed, output)
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        events = continuation
        Task { [weak self] in
            for await event in stream { await self?.took(event) }
        }
    }

    nonisolated func tell(_ event: Event) { events.yield(event) }

    // MARK: - From the source

    var interval: Duration { frameRate.map { .seconds(1 / $0) } ?? .seconds(1) }

    var inFlight: Int {
        guard wanted != nil, !encoderFailed else { return ViewLedger.maximumInFlight }
        return (isFresh ? 1 : 0) + (encoding != nil || making != nil ? 1 : 0)
    }

    func canvasChanged(_ change: CanvasChange) {
        guard !ended else { return }
        self.change = change
        changedAt = ScreenClock.seconds
        isFresh = true
        advance()
    }

    func held(_ reason: RemoteViewReason) async {
        hold = reason
        await sayReason()
    }

    func resumed() async {
        hold = nil
        await sayReason()
    }

    func tick() async {
        guard !ended else { return }
        waitsForTick = false
        replaceSilentEncoder()
        let rate = pacer.encoderRate
        if let encoder, abs(rate - bitRate) > bitRate / 10 {
            bitRate = rate
            encoder.setBitRate(rate)
        }
        await sayReason()
        advance()
    }

    func end() {
        guard !ended else { return }
        ended = true
        events.finish()
        retry?.cancel()
        encoder?.invalidate()
        (encoder, picture) = (nil, nil)
    }

    // MARK: - From the viewer

    private func took(_ event: Event) async {
        guard !ended else { return }
        switch event {
        case .view(let view): await show(view)
        case .done(let display, let sequence, let held, let now):
            guard display == self.display, pacer.done(sequence, held: held, at: now) else {
                await output([.broken])
                return
            }
        case .keyFrame: needsKey = true
        case .roundTrip(let seconds): pacer.measured(roundTrip: seconds, at: ScreenClock.seconds)
        }
        advance()
    }

    private func show(_ view: ViewRequest) async {
        let wasShown = wanted != nil
        self.view = view
        guard wanted != nil else {
            // A viewer that looks away for hours holds none of the Mac's encoders.
            encoder?.invalidate()
            (encoder, picture) = (nil, nil)
            freed()
            return
        }
        if !wasShown { needsKey = true }
        isFresh = change != nil
        await sayReason()
        freed()
    }

    private var wanted: ViewRequest.Display? { view?.displays.first { $0.id == display } }

    private var frameRate: Double? {
        guard let view, wanted != nil else { return nil }
        return min(timing.fastest, Double(view.frameRate))
    }

    private var codec: VideoCodec? {
        guard let view else { return nil }
        // Apple's encoder makes H.264 sooner than HEVC at the same picture.
        return [VideoCodec.h264, .hevc].first { view.codecs.contains($0.flag) }
    }

    private func sayReason() async {
        guard !ended, view != nil else { return }
        let reason: NoPicture? =
            if let hold {
                NoPicture(rawValue: hold.code) ?? .captureFailed
            } else if codec == nil || encoderFailed {
                .encoderUnavailable
            } else {
                nil
            }
        guard saidReason != .some(reason) else { return }
        saidReason = .some(reason)
        await output([.picture(reason)])
    }

    // MARK: - The encoder

    // The canvas fitted into what the viewer shows, never enlarged, its shape kept.
    private func settings() -> PictureEncoderSettings? {
        guard let wanted, let codec, let change else { return nil }
        let (width, height) = (Double(change.size.width), Double(change.size.height))
        let scale = min(
            1, Double(wanted.width) / width, Double(wanted.height) / height,
            Double(Self.longestSide) / max(width, height),
            (Double(Self.maximumPixels) / (width * height)).squareRoot())
        func side(_ pixels: Double) -> Int { max(2, Int(pixels * scale / 2) * 2) }
        return PictureEncoderSettings(codec: codec, width: side(width), height: side(height))
    }

    // Nil while the session is being made.
    private func session(at now: Double) -> (any PictureEncoder)? {
        guard let settings = settings() else { return nil }
        if let encoder, encoder.settings == settings { return encoder }
        encoder?.invalidate()
        (encoder, picture) = (nil, nil)
        guard making == nil, !waitsForTick else { return nil }
        let left = madeAt + timing.betweenEncoders - now
        guard left <= 0 else {
            tryAgain(in: left)
            return nil
        }
        madeAt = now
        make(settings)
        return nil
    }

    // On a thread of its own, as the views' encoders: VideoToolbox may wait for an answer of the Mac's that never comes.
    // One at a time, so such a Mac holds one thread a viewer.
    private func make(_ settings: PictureEncoderSettings) {
        attempts += 1
        let attempt = attempts
        making = attempt
        let (makeEncoder, rate, frameRate) = (makeEncoder, pacer.encoderRate, frameRate ?? timing.fastest)
        bitRate = rate
        let thread = Thread { [weak self] in
            let made = Result { try makeEncoder(settings, rate, frameRate) }
            guard let self else {
                (try? made.get())?.invalidate()
                return
            }
            Task { await self.made(made) }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        Self.timers.asyncAfter(deadline: .now() + timing.encoderLimit) { [weak self] in
            guard let self else { return }
            Task { await self.late(attempt) }
        }
    }

    private func made(_ made: Result<any PictureEncoder, any Error>) async {
        making = nil
        switch made {
        case .success(let session):
            guard !ended, wanted != nil else { return session.invalidate() }
            encoder = session
            configuration &+= 1
            (isConfigured, needsKey, encoderFailed) = (false, true, false)
            pieces = PictureChange()
            isFresh = change != nil
        case .failure(let error):
            Self.logger.notice("A screen's encoder failed: \(String(describing: error), privacy: .public)")
            (encoderFailed, waitsForTick) = (true, true)
        }
        await sayReason()
        advance()
        freed()
    }

    private func late(_ attempt: UInt64) async {
        guard making == attempt, !ended else { return }
        Self.logger.notice("A screen's encoder didn't come in time")
        encoderFailed = true
        await sayReason()
    }

    // Its answer may still come, which `took` then knows by the job's number.
    private func replaceSilentEncoder() {
        guard let encoding, ScreenClock.seconds - encoding.since >= timing.longestEncode else { return }
        Self.logger.notice("A screen's encoder took a picture and gave nothing back")
        if let encoder {
            // Its end may wait for the same answer.
            Thread.detachNewThread { encoder.invalidate() }
        }
        (encoder, self.encoding) = (nil, nil)
        (picture, needsKey, isFresh) = (nil, true, change != nil)
    }

    // MARK: - Encoding

    private func advance() {
        guard !ended, encoding == nil, hold == nil, let change, let frameRate, codec != nil else { return }
        guard isFresh || needsKey || (picture != nil && !quantizer.isSharp) else { return }
        let now = ScreenClock.seconds
        var start = lastDue + Self.leastInterval / frameRate
        if needsKey { start = max(start, lastKeyAt + timing.betweenKeyFrames) }
        if !isFresh, !needsKey, let picture { start = max(start, picture.takenAt + timing.stays / frameRate) }
        let wait = max(start - now, pacer.wait(at: now))
        guard wait <= 0.0005 else { return tryAgain(in: wait) }
        guard let encoder = session(at: now) else { return }
        do {
            var isNew = false
            if isFresh || picture == nil {
                switch try take(from: encoder, change) {
                case .none: return
                case .same where !needsKey: return advance()
                case .same: break
                case .new: isNew = true
                }
            }
            guard let picture else { return }
            try encode(picture.buffer, with: encoder, picture.change, picture.takenAt, isNew: isNew, at: now)
        } catch {
            Self.logger.notice("A picture wasn't encoded: \(String(describing: error), privacy: .public)")
            startOver(in: 1 / frameRate)
        }
        freed()
    }

    private enum Taken { case none, same, new }

    private func take(from encoder: any PictureEncoder, _ change: CanvasChange) throws -> Taken {
        isFresh = false
        guard let buffer = try canvas.withCanvas({ try encoder.picture(of: $0) }) else { return .none }
        // A frame of the display's new size goes out though it looks the same: the viewer's presses are aimed by it.
        if let picture, picture.change.display == change.display, PictureChange.isSame(picture.buffer, buffer) {
            return .same
        }
        picture = (buffer, change, changedAt)
        return .new
    }

    private func encode(
        _ buffer: CVPixelBuffer, with encoder: any PictureEncoder, _ change: CanvasChange, _ takenAt: Double,
        isNew: Bool, at now: Double
    ) throws {
        let isKey = needsKey
        jobs += 1
        var job = Job(
            number: jobs, configuration: configuration, change: change, takenAt: takenAt, isKey: isKey,
            isRefinement: !isNew && !isKey, pieces: PictureChange.Pieces(), quantizerBefore: quantizer.value)
        if isNew {
            job.pieces = pieces.pieces(in: buffer)
            quantizer.prepare(job.pieces, capacity: pacer.capacity)
        } else if job.isRefinement {
            quantizer.sharpen(capacity: pacer.capacity)
        }
        try encoder.encode(buffer, at: now, key: isKey, quantizer: quantizer.value) { [weak self, job] encoded in
            Task(priority: .high) { await self?.took(encoded, job) }
        }
        encoding = (job.number, now)
        lastDue = isNew ? max(takenAt, lastDue + Self.leastInterval / (frameRate ?? timing.fastest)) : now
        if isKey { (needsKey, lastKeyAt) = (false, now) }
    }

    private func took(_ encoded: EncodedPicture?, _ job: Job) async {
        guard !ended, job.number == encoding?.number else { return }
        guard let encoded, job.configuration == configuration, let encoder else {
            encoding = nil
            needsKey = needsKey || job.isKey
            return startOver(in: 1 / (frameRate ?? timing.fastest))
        }
        let bytes = encoded.data.count
        if isTooHeavy(bytes, job) {
            encoding = nil
            isRemade = true
            // The encoder builds on the frame thrown away.
            (needsKey, lastKeyAt) = (true, -.infinity)
            quantizer.remake()
            return advance()
        }
        isRemade = false
        if job.isRefinement {
            quantizer.sharpened(from: job.quantizerBefore, bytes: bytes)
        } else if !encoded.isKey {
            quantizer.encoded(
                bytes: bytes, new: job.pieces.new, room: pacer.encoderRate / (frameRate ?? timing.fastest) / 8)
        }
        sequence &+= 1
        var outputs: [Output] = []
        if encoded.isKey, !isConfigured, let format = encoded.format {
            isConfigured = true
            outputs.append(
                .configuration(
                    VideoConfiguration(
                        display: display, configuration: configuration, width: UInt16(encoder.settings.width),
                        height: UInt16(encoder.settings.height), codec: format.codec, record: format.record)))
        }
        outputs.append(
            .frame(
                VideoFrame(
                    display: display, configuration: configuration, isKey: encoded.isKey, sequence: sequence,
                    microseconds: UInt64(max(0, job.takenAt - started) * 1e6), data: encoded.data),
                of: job.change.display))
        pacer.sent(sequence, bytes: bytes, at: ScreenClock.seconds)
        await output(outputs)
        encoding = nil
        advance()
        freed()
    }

    private func isTooHeavy(_ bytes: Int, _ job: Job) -> Bool {
        guard !isRemade, !job.isRefinement else { return false }
        return bytes > ScreenWire.largestToViewer / 2
            || (quantizer.value < Quantizer.coarse && Double(bytes) * 8 / pacer.capacity > timing.longestFrame)
    }

    private func startOver(in seconds: Double) {
        picture = nil
        isFresh = change != nil
        tryAgain(in: seconds)
    }

    private func tryAgain(in seconds: Double) {
        guard seconds.isFinite else { return }
        retry?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.assumeIsolated { $0.advance() } }
        retry = item
        queue.asyncAfter(deadline: .now() + max(0.001, seconds), execute: item)
    }
}
