import OSMatesScreenWire

// Shows one display's frames.
@MainActor public protocol ScreenRendering: AnyObject {
    func configure(_ configuration: VideoConfiguration)
    // False when the frame can't be shown and a key frame is needed.
    func show(_ frame: VideoFrame) -> Bool
    // Takes the last picture away.
    func clear()
}

#if !os(watchOS)
    import AVFoundation

    // The system's decoder and display. No clock runs: each frame is marked to show at once.
    @MainActor public final class ScreenLayer: ScreenRendering {
        public let layer = AVSampleBufferDisplayLayer()
        private let renderer: AVSampleBufferVideoRenderer
        private let synchronizer = AVSampleBufferRenderSynchronizer()
        // An AVSampleBufferVideoRenderer.Receiver, from 27 on.
        private var receiver: Any?
        private var format: CMVideoFormatDescription?
        private var configuration: UInt8?

        public init() {
            renderer = layer.sampleBufferRenderer
            layer.videoGravity = .resizeAspect
            if #available(iOS 27, macOS 27, *) { receiver = synchronizer.sampleBufferReceiver(adding: renderer) }
        }

        public func configure(_ configuration: VideoConfiguration) {
            format = Samples.format(of: configuration)
            self.configuration = format == nil ? nil : configuration.configuration
        }

        public func show(_ frame: VideoFrame) -> Bool {
            guard frame.configuration == configuration, let format,
                let sample = Samples.sample(of: frame, format: format)
            else { return false }
            if #available(iOS 27, macOS 27, *), let receiver = receiver as? AVSampleBufferVideoRenderer.Receiver {
                switch receiver.enqueueImmediately(CMReadySampleBuffer(unsafeBuffer: sample)) {
                case .enqueued: return true
                case .enqueuedWithDecodeFailures, .cancelledDueToFlush: return false
                case .cancelledDueToFlushRequiredToResume, .cancelledDueToError:
                    receiver.flush()
                    return false
                @unknown default: return false
                }
            }
            if renderer.requiresFlushToResumeDecoding || renderer.status == .failed {
                renderer.flush()
                return false
            }
            renderer.enqueue(sample)
            return true
        }

        public func clear() {
            configuration = nil
            if #available(iOS 27, macOS 27, *), let receiver = receiver as? AVSampleBufferVideoRenderer.Receiver {
                Task { await receiver.flush(removingDisplayedImage: true) }
            } else {
                renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            }
        }
    }
#endif
