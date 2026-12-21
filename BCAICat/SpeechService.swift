import Foundation
import AVFoundation

/// Keeps the host app alive in the background (audio background mode) by
/// playing an inaudible 1-LSB loop, and speaks answers with AVSpeechSynthesizer.
/// The broadcast extension cannot own an audio session reliably, so TTS lives here.
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var keepAlivePlayer: AVAudioPlayer?
    private(set) var keepAliveRunning = false
    var onSpeakingChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func startKeepAlive() {
        guard !keepAliveRunning else { return }
        activateSession()
        let data = SpeechService.makeSilentWAV(seconds: 1.0, sampleRate: 44100)
        do {
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = -1
            player.volume = 1.0
            player.prepareToPlay()
            player.play()
            keepAlivePlayer = player
        } catch {
            keepAlivePlayer = nil
        }
        keepAliveRunning = true
    }

    func stopKeepAlive() {
        synthesizer.stopSpeaking(at: .immediate)
        keepAlivePlayer?.stop()
        keepAlivePlayer = nil
        keepAliveRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func speak(_ text: String, rate: Float) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activateSession()
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, rate))
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Keep trying; TTS may still work with system defaults.
        }
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended && keepAliveRunning {
            activateSession()
            keepAlivePlayer?.play()
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        onSpeakingChanged?(true)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onSpeakingChanged?(false)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onSpeakingChanged?(false)
    }

    /// Generates a tiny mono 16-bit WAV with a 1-LSB square wave. It is
    /// effectively silent (-90 dB) but keeps the audio pipeline active.
    static func makeSilentWAV(seconds: Double, sampleRate: Double) -> Data {
        let numSamples = Int(seconds * sampleRate)
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataSize = UInt32(numSamples) * UInt32(blockAlign)

        var data = Data()
        func appendASCII(_ s: String) { data.append(contentsOf: s.utf8) }
        func appendLE32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE32(36 + dataSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE32(16)
        appendLE16(1) // PCM
        appendLE16(channels)
        appendLE32(UInt32(sampleRate))
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(bitsPerSample)
        appendASCII("data")
        appendLE32(dataSize)

        var samples = [Int16](repeating: 0, count: numSamples)
        for i in 0..<numSamples {
            samples[i] = (i / 64) % 2 == 0 ? 1 : -1
        }
        samples.withUnsafeBytes { raw in
            data.append(contentsOf: raw)
        }
        return data
    }
}
