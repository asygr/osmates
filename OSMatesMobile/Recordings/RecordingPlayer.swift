import AVKit
import OSMatesMobileDomain
import OSMatesMobilePresentation
import SwiftUI
import UniformTypeIdentifiers

// The system's player on videos that stay on the Mac, one after the other.
@Observable
final class RecordingPlayer {
    let player = AVPlayer()
    private(set) var videoID: String
    private(set) var hasFailed = false
    private(set) var failure: MacFailure?
    @ObservationIgnored private let model: RecordingModel
    @ObservationIgnored private var loader: RecordingLoader?
    @ObservationIgnored private var status: Task<Void, Never>?
    @ObservationIgnored private var end: Task<Void, Never>?
    @ObservationIgnored private var time: Any?

    // Nil for a recording of pictures.
    init?(_ model: RecordingModel) {
        guard let first = model.recording.videos.first else { return nil }
        self.model = model
        videoID = first.id
        player.allowsExternalPlayback = false
        load(first.id)
        time = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.played(to: time.seconds) }
        }
    }

    func show(_ place: VideoPlace) {
        if place.videoID == videoID, !hasFailed {
            seek(to: place.second)
        } else {
            load(place.videoID, at: place.second, plays: player.rate != 0)
        }
    }

    func loadAgain() { load(videoID) }
    func pause() { player.pause() }

    private func load(_ id: String, at second: Double = 0, plays: Bool = false) {
        guard let url = URL(string: "osmates-recording://video")?.appending(path: id + ".mp4") else { return }
        videoID = id
        (hasFailed, failure) = (false, nil)
        let loader = RecordingLoader(model, of: id) { [weak self] failure in
            guard self?.videoID == id else { return }
            self?.failure = failure
            self?.hasFailed = true
        }
        self.loader = loader
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(loader, queue: .main)
        let item = AVPlayerItem(asset: asset)
        player.pause()
        player.replaceCurrentItem(with: item)
        status?.cancel()
        status = Task { [weak self] in
            for await status in item.publisher(for: \.status).values where status != .unknown {
                if status == .failed { self?.hasFailed = true } else { self?.begin(at: second, plays: plays) }
                return
            }
        }
        end?.cancel()
        end = Task { [weak self] in
            let ends = NotificationCenter.default.publisher(
                for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            for await _ in ends.map({ _ in () }).values { self?.goOn(after: id) }
        }
    }

    private func begin(at second: Double, plays: Bool) {
        if second > 0 { seek(to: second) }
        if plays { player.play() }
    }

    private func goOn(after id: String) {
        guard let next = model.video(after: id) else { return }
        load(next, plays: true)
    }

    private func seek(to second: Double) {
        player.seek(
            to: CMTime(seconds: second, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func played(to second: Double) {
        guard player.rate != 0 else { return }
        Task { [model, videoID] in await model.played(to: VideoPlace(videoID, at: second)) }
    }

    isolated deinit {
        status?.cancel()
        end?.cancel()
        if let time { player.removeTimeObserver(time) }
    }
}

// AVFoundation can't show the device's certificate to a Mac, so it asks here and the app's own connection reads.
final class RecordingLoader: NSObject {
    // Each request is a line in the Mac's audit trail, so a film that plays asks for more and more at once.
    private static let firstPiece: Int64 = 1 << 20
    private static let largestPiece: Int64 = 8 << 20

    private let model: RecordingModel
    private let videoID: String
    private var tag: String?
    private var total: Int64?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let failed: (MacFailure) -> Void

    init(_ model: RecordingModel, of videoID: String, failed: @escaping (MacFailure) -> Void) {
        self.model = model
        self.videoID = videoID
        self.failed = failed
    }

    private func read(_ bytes: Range<Int64>) async throws(MacFailure) -> MediaPart {
        let part = try await model.video(videoID, bytes: bytes, tag: tag)
        (tag, total) = (part.tag, part.totalBytes)
        return part
    }

    private func answer(_ request: AVAssetResourceLoadingRequest) async {
        defer { tasks[ObjectIdentifier(request)] = nil }
        do throws(MacFailure) {
            if let information = request.contentInformationRequest {
                if total == nil { _ = try await read(0..<2) }
                information.contentType = UTType.mpeg4Movie.identifier
                information.contentLength = total ?? 0
                information.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest { try await fill(data, of: request) }
            if !request.isCancelled { request.finishLoading() }
        } catch {
            guard !request.isCancelled else { return }
            failed(error)
            request.finishLoading(with: error)
        }
    }

    private func fill(
        _ data: AVAssetResourceLoadingDataRequest, of request: AVAssetResourceLoadingRequest
    ) async throws(MacFailure) {
        var piece = Self.firstPiece
        while !request.isCancelled {
            let last = data.requestedOffset + Int64(data.requestedLength)
            let end = data.requestsAllDataToEndOfResource ? total ?? last : min(last, total ?? last)
            guard data.currentOffset < end else { return }
            let part = try await read(data.currentOffset..<min(data.currentOffset + piece, end))
            guard !part.data.isEmpty else { throw .unreachable }
            guard !request.isCancelled else { return }
            data.respond(with: part.data)
            piece = min(piece * 2, Self.largestPiece)
        }
    }
}

extension RecordingLoader: @MainActor AVAssetResourceLoaderDelegate {
    func resourceLoader(
        _ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        tasks[ObjectIdentifier(request)] = Task { await answer(request) }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
}

struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        // A machine's screen isn't for the Lock Screen.
        controller.updatesNowPlayingInfoCenter = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
