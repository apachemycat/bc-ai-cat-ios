import Foundation
import CoreImage
import CoreVideo
import Vision

/// Runs inside the Broadcast Upload Extension. Keeps memory low: crop the
/// configured comment band, downscale it, run on-device Vision OCR, filter
/// for questions and call the LLM one request at a time.
final class BroadcastProcessor {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: true])
    private let pipeline = QuestionPipeline()
    private let llmClient = LlmClient()
    private let llmQueue = DispatchQueue(label: "com.bcaicat.broadcast.llm", qos: .utility)
    private let lock = NSLock()
    private var llmBusy = false

    func process(pixelBuffer: CVPixelBuffer, orientationRaw: UInt32, config: AppConfig) {
        autoreleasepool {
            let startedAt = CFAbsoluteTimeGetCurrent()
            let lines = recognizeLines(pixelBuffer: pixelBuffer, orientationRaw: orientationRaw, config: config)
            let text = lines.joined(separator: "\n")
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
            ConfigStore.updateStatus { status in
                status.extensionRunning = true
                status.updatedAt = Date().timeIntervalSince1970
                status.lastOCR = String(text.prefix(400))
                if lines.isEmpty == false {
                    status.lastError = ""
                }
            }
            guard !lines.isEmpty else { return }

            lock.lock()
            let busy = llmBusy
            lock.unlock()
            guard !busy else { return }

            guard let candidate = pipeline.pickQuestion(from: lines, config: config) else { return }
            ConfigStore.updateStatus { status in
                status.updatedAt = Date().timeIntervalSince1970
                status.lastQuestion = candidate.content
                status.lastOCR = String(text.prefix(400)) + "\n[OCR \(elapsedMs)ms]"
            }

            lock.lock()
            if llmBusy {
                lock.unlock()
                return
            }
            llmBusy = true
            lock.unlock()

            let question = candidate.content
            llmQueue.async { [weak self] in
                guard let self = self else { return }
                let result = self.llmClient.ask(question: question, config: config)
                self.lock.lock()
                self.llmBusy = false
                self.lock.unlock()
                if let answer = result.text, !answer.isEmpty {
                    Outbox.enqueue(question: question, answer: answer)
                    ConfigStore.updateStatus { status in
                        status.updatedAt = Date().timeIntervalSince1970
                        status.lastQuestion = question
                        status.lastAnswer = answer
                        status.lastError = ""
                    }
                } else {
                    let message = result.error ?? "LLM 调用失败"
                    ConfigStore.updateStatus { status in
                        status.updatedAt = Date().timeIntervalSince1970
                        status.lastError = message
                    }
                }
            }
        }
    }

    // MARK: - Image pipeline

    private func recognizeLines(pixelBuffer: CVPixelBuffer, orientationRaw: UInt32, config: AppConfig) -> [String] {
        guard let cgImage = cropToCGImage(pixelBuffer: pixelBuffer, orientationRaw: orientationRaw, config: config) else {
            return []
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.008
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        guard let observations = request.results, !observations.isEmpty else { return [] }
        return mergeRows(observations)
    }

    private func cropToCGImage(pixelBuffer: CVPixelBuffer, orientationRaw: UInt32, config: AppConfig) -> CGImage? {
        let orientation = CGImagePropertyOrientation(rawValue: orientationRaw) ?? .up
        let source = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let top = CGFloat(min(max(config.cropTop, 0), 1))
        let bottom = CGFloat(min(max(config.cropBottom, 0), 1))
        let left = CGFloat(min(max(config.cropLeft, 0), 1))
        let right = CGFloat(min(max(config.cropRight, 0), 1))
        guard bottom > top + 0.02, right > left + 0.02 else { return nil }
        let cropRect = CGRect(
            x: extent.minX + extent.width * left,
            y: extent.minY + extent.height * (1 - bottom),
            width: extent.width * (right - left),
            height: extent.height * (bottom - top)
        ).integral
        guard cropRect.width > 8, cropRect.height > 8 else { return nil }
        let cropped = source.cropped(to: cropRect)
        let maxWidth: CGFloat = 900
        let scale = min(1.0, maxWidth / max(1, cropped.extent.width))
        let scaled = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return ciContext.createCGImage(scaled, from: scaled.extent)
    }

    private func mergeRows(_ observations: [VNRecognizedTextObservation]) -> [String] {
        struct Item {
            let rect: CGRect
            let text: String
        }
        let items: [Item] = observations.compactMap { obs in
            guard let top = obs.topCandidates(1).first, top.confidence > 0.25 else { return nil }
            let text = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }
            return Item(rect: obs.boundingBox, text: text)
        }.sorted { $0.rect.midY > $1.rect.midY }

        var lines: [String] = []
        var row: [Item] = []
        var rowY: CGFloat = 0
        var rowHeight: CGFloat = 0.02

        func flush() {
            guard !row.isEmpty else { return }
            let sorted = row.sorted { $0.rect.minX < $1.rect.minX }
            let joined = sorted.map { $0.text }.joined(separator: " ")
            if !joined.isEmpty { lines.append(joined) }
            row.removeAll()
        }

        for item in items {
            if row.isEmpty {
                row = [item]
                rowY = item.rect.midY
                rowHeight = item.rect.height
                continue
            }
            let tolerance = max(0.012, rowHeight * 0.6)
            if abs(item.rect.midY - rowY) <= tolerance {
                row.append(item)
                rowY = (rowY * CGFloat(row.count - 1) + item.rect.midY) / CGFloat(row.count)
                rowHeight = max(rowHeight, item.rect.height)
            } else {
                flush()
                row = [item]
                rowY = item.rect.midY
                rowHeight = item.rect.height
            }
        }
        flush()
        return lines
    }
}
