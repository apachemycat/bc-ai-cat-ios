import ReplayKit
import CoreMedia
import CoreVideo

/// ReplayKit Broadcast Upload Extension entry point.
/// Video-only: audio buffers are ignored completely (不采集音频).
final class SampleHandler: RPBroadcastSampleHandler {
    private let processor = BroadcastProcessor()
    private let frameQueue = DispatchQueue(label: "com.bcaicat.broadcast.frames", qos: .utility)
    private let stateLock = NSLock()
    private var lastFrameAt: CFTimeInterval = 0
    private var processing = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        ConfigStore.updateStatus { status in
            status.extensionRunning = true
            status.updatedAt = Date().timeIntervalSince1970
            status.lastError = ""
        }
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        ConfigStore.updateStatus { status in
            status.extensionRunning = false
            status.updatedAt = Date().timeIntervalSince1970
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        let config = ConfigStore.load()
        let interval = min(3.0, max(0.5, config.ocrInterval))
        let now = CFAbsoluteTimeGetCurrent()

        stateLock.lock()
        if processing || now - lastFrameAt < interval {
            stateLock.unlock()
            return
        }
        processing = true
        lastFrameAt = now
        stateLock.unlock()

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            finishProcessing()
            return
        }
        let retained = Unmanaged.passRetained(pixelBuffer)
        var orientationRaw: UInt32 = 1
        if let number = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
            orientationRaw = number.uint32Value
        }

        frameQueue.async { [weak self] in
            defer {
                retained.release()
                self?.finishProcessing()
            }
            let buffer = retained.takeUnretainedValue()
            self?.processor.process(pixelBuffer: buffer, orientationRaw: orientationRaw, config: config)
        }
    }

    private func finishProcessing() {
        stateLock.lock()
        processing = false
        stateLock.unlock()
    }
}
