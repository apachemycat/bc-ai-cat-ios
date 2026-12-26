import Foundation
import CoreImage
import CoreVideo
import Vision

/// Runs inside the Broadcast Upload Extension. Video-only, small footprint:
/// crop the configured comment band, downscale, run on-device Vision OCR and
/// post the recognized lines to the host app on 127.0.0.1.
final class BroadcastProcessor {
    // Hardware (Metal) rendering: the software renderer made every frame
    // crawl on-device and throttled the effective OCR rate well below the
    // configured interval.
    private let ciContext = CIContext()
    private let bridge = LocalBridge()

    func config() -> AppConfig {
        bridge.currentConfig()
    }

    func process(pixelBuffer: CVPixelBuffer, orientationRaw: UInt32, config: AppConfig) {
        autoreleasepool {
            let lines = recognizeLines(pixelBuffer: pixelBuffer, orientationRaw: orientationRaw, config: config)
            bridge.send(lines: lines)
        }
    }

    // MARK: - Image pipeline

    private func recognizeLines(pixelBuffer: CVPixelBuffer, orientationRaw: UInt32, config: AppConfig) -> [String] {
        guard let cgImage = cropToCGImage(pixelBuffer: pixelBuffer, orientationRaw: orientationRaw, config: config) else {
            return []
        }
        let request = VNRecognizeTextRequest()
        // .fast + no language correction keeps a frame well under the 1 s
        // sampling interval; .accurate with correction was the main latency
        // source (frames were dropped while a previous OCR was still running).
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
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
