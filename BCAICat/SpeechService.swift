import Foundation
import AVFoundation

enum MicInjectionPermissionState: Equatable {
    case unsupportedOS
    case serviceDisabled
    case undetermined
    case denied
    case granted
}

struct MicInjectionStatus: Equatable {
    var permission: MicInjectionPermissionState = .undetermined
    var channelAvailable = false
    var everChannelAvailable = false
    var channelAvailableAt: TimeInterval = 0
    var injectionEnabled = false
    var lastError = ""
    var lastEvent = ""
    var updatedAt: TimeInterval = 0

    /// Permission granted, injection mode preferred, and a compatible call/live
    /// input stream was exposed during this run (iOS 18.2+).
    var isSupported: Bool {
        permission == .granted && injectionEnabled && (channelAvailable || everChannelAvailable)
    }
}

/// Keeps the host app alive in the background (audio background mode) by
/// playing an inaudible 1-LSB loop, and speaks answers with AVSpeechSynthesizer.
/// The broadcast extension cannot own an audio session reliably, so TTS lives here.
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var keepAlivePlayer: AVAudioPlayer?
    private(set) var keepAliveRunning = false
    var onSpeakingChanged: ((Bool) -> Void)?

    private(set) var injectionStatus = MicInjectionStatus()
    var onInjectionStatusChanged: ((MicInjectionStatus) -> Void)?
    private var injectionCapabilitiesObserver: NSObjectProtocol?
    private var injectionPermissionRequestInFlight = false
    private var lastInjectionEvent = ""
    private var everChannelAvailable = false
    private var channelAvailableAt: TimeInterval = 0
    private var lastReportedChannelAvailable = false

    override init() {
        super.init()
        synthesizer.delegate = self
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        if #available(iOS 18.2, *) {
            injectionCapabilitiesObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.microphoneInjectionCapabilitiesChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                self?.handleInjectionCapabilitiesChange(notification)
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let observer = injectionCapabilitiesObserver {
            NotificationCenter.default.removeObserver(observer)
        }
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

    func stopKeepAlive(deactivateSession: Bool = true) {
        synthesizer.stopSpeaking(at: .immediate)
        keepAlivePlayer?.stop()
        keepAlivePlayer = nil
        keepAliveRunning = false
        // MusicService plays in the same session; keep it active when music
        // is still running independently of listening.
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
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

    /// Shared by MusicService: same .spokenAudio session means its
    /// AVAudioPlayer is injected into the mic just like TTS.
    func activateSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            if #available(iOS 18.2, *),
               AVAudioApplication.shared.microphoneInjectionPermission == .granted {
                try? session.setPreferredMicrophoneInjectionMode(.spokenAudio)
            }
            try session.setActive(true)
        } catch {
            // Keep trying; TTS may still work with system defaults.
        }
        refreshInjectionStatus(autoEnable: true)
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

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        if keepAliveRunning {
            activateSession()
            keepAlivePlayer?.play()
        }
        refreshInjectionStatus(autoEnable: true)
    }

    // MARK: - Microphone injection (iOS 18.2+ "Add Audio in Calls")

    /// Probes whether the system currently supports mixing our TTS into another
    /// app's microphone input stream, asks for permission on first use, and
    /// enables spoken-audio injection automatically when possible.
    func refreshInjectionStatus(autoEnable: Bool = true) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.refreshInjectionStatus(autoEnable: autoEnable)
            }
            return
        }

        guard #available(iOS 18.2, *) else {
            var status = injectionStatus
            status.permission = .unsupportedOS
            status.channelAvailable = false
            status.injectionEnabled = false
            status.lastError = ""
            status.lastEvent = lastInjectionEvent
            status.updatedAt = Date().timeIntervalSince1970
            publishInjectionStatus(status)
            return
        }

        let session = AVAudioSession.sharedInstance()
        let nowAvailable = session.isMicrophoneInjectionAvailable
        if nowAvailable != lastReportedChannelAvailable {
            if nowAvailable {
                everChannelAvailable = true
                channelAvailableAt = Date().timeIntervalSince1970
                lastInjectionEvent = "检测到注入通道可用"
            } else {
                lastInjectionEvent = "注入通道已不可用"
            }
            lastReportedChannelAvailable = nowAvailable
        }
        var status = MicInjectionStatus()
        status.permission = Self.mapPermission(AVAudioApplication.shared.microphoneInjectionPermission)
        status.channelAvailable = nowAvailable
        status.everChannelAvailable = everChannelAvailable
        status.channelAvailableAt = channelAvailableAt
        status.injectionEnabled = session.preferredMicrophoneInjectionMode == .spokenAudio
        status.lastError = injectionStatus.lastError
        status.lastEvent = lastInjectionEvent
        status.updatedAt = Date().timeIntervalSince1970

        if autoEnable {
            switch status.permission {
            case .undetermined:
                requestInjectionPermissionIfNeeded()
            case .granted:
                if !status.injectionEnabled {
                    do {
                        try enableInjectionPreference()
                        status.lastError = ""
                    } catch {
                        status.lastError = "开启注入失败: \(error.localizedDescription)"
                    }
                }
                status.injectionEnabled = session.preferredMicrophoneInjectionMode == .spokenAudio
                status.channelAvailable = session.isMicrophoneInjectionAvailable
            case .serviceDisabled, .denied, .unsupportedOS:
                break
            }
        }
        publishInjectionStatus(status)
    }

    @available(iOS 18.2, *)
    private func enableInjectionPreference() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .default
            || !session.categoryOptions.contains(.mixWithOthers) {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try session.setPreferredMicrophoneInjectionMode(.spokenAudio)
        try session.setActive(true)
    }

    @available(iOS 18.2, *)
    private func requestInjectionPermissionIfNeeded() {
        guard !injectionPermissionRequestInFlight else { return }
        injectionPermissionRequestInFlight = true
        AVAudioApplication.requestMicrophoneInjectionPermission { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.injectionPermissionRequestInFlight = false
                let granted = (result == .granted)
                self.lastInjectionEvent = "权限请求: \(Self.describePermission(result))"
                self.refreshInjectionStatus(autoEnable: granted)
            }
        }
    }

    @available(iOS 18.2, *)
    private func handleInjectionCapabilitiesChange(_ notification: Notification) {
        refreshInjectionStatus(autoEnable: true)
    }

    private func publishInjectionStatus(_ status: MicInjectionStatus) {
        injectionStatus = status
        onInjectionStatusChanged?(status)
    }

    @available(iOS 18.2, *)
    private static func mapPermission(_ permission: AVAudioApplication.MicrophoneInjectionPermission) -> MicInjectionPermissionState {
        switch permission {
        case .serviceDisabled: return .serviceDisabled
        case .undetermined: return .undetermined
        case .denied: return .denied
        case .granted: return .granted
        @unknown default: return .undetermined
        }
    }

    @available(iOS 18.2, *)
    private static func describePermission(_ permission: AVAudioApplication.MicrophoneInjectionPermission) -> String {
        switch permission {
        case .serviceDisabled: return "serviceDisabled"
        case .undetermined: return "undetermined"
        case .denied: return "denied"
        case .granted: return "granted"
        @unknown default: return "unknown"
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
