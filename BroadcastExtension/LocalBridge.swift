import Foundation

/// Talks to the host app over loopback 127.0.0.1:18765.
/// - fetches the crop config every few seconds
/// - posts recognized lines after each processed frame
/// If the host app is suspended/unavailable these requests simply fail and the
/// extension keeps capturing with the last/default config.
final class LocalBridge {
    static let baseURL = URL(string: "http://127.0.0.1:18765")!

    private let lock = NSLock()
    private var cachedConfig = AppConfig()
    private var lastFetchAt: TimeInterval = 0

    func currentConfig() -> AppConfig {
        lock.lock()
        let config = cachedConfig
        let now = Date().timeIntervalSince1970
        let shouldFetch = now - lastFetchAt > 5
        if shouldFetch { lastFetchAt = now }
        lock.unlock()
        if shouldFetch { fetchConfig() }
        return config
    }

    func send(lines: [String]) {
        var request = URLRequest(url: LocalBridge.baseURL.appendingPathComponent("ocr"))
        request.httpMethod = "POST"
        request.timeoutInterval = 1.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(OcrPayload(lines: lines)) else { return }
        request.httpBody = body
        URLSession.shared.dataTask(with: request).resume()
    }

    private func fetchConfig() {
        var request = URLRequest(url: LocalBridge.baseURL.appendingPathComponent("config"))
        request.timeoutInterval = 1.0
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data = data,
                  let config = try? JSONDecoder().decode(AppConfig.self, from: data) else { return }
            guard let self = self else { return }
            self.lock.lock()
            self.cachedConfig = config
            self.lock.unlock()
        }.resume()
    }
}
