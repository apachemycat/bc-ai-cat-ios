import Foundation

/// Host-app-only persistence. The extension never reads UserDefaults: it asks
/// the local server for the config over 127.0.0.1.
enum AppConfigStore {
    private static let key = "bcaicat.config.v1"

    static func load() -> AppConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return config
    }

    static func save(_ config: AppConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
