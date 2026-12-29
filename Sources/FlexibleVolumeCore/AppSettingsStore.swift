import Foundation

/// Persists per-application volume, mute, and preferred output device settings.
public struct AppSettingsStore: Sendable {
    private let suiteName: String?
    private let storageKey: String

    public init(suiteName: String? = nil, storageKey: String = "com.flexiblevolume.appSettings.v1") {
        self.suiteName = suiteName
        self.storageKey = storageKey
    }

    private func defaults() -> UserDefaults {
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            return custom
        }
        return .standard
    }

    public func load() -> [String: AppVolumeSetting] {
        guard let data = defaults().data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: AppVolumeSetting].self, from: data) else {
            return [:]
        }
        return decoded
    }

    public func save(_ settings: [String: AppVolumeSetting]) {
        // Only persist non-default settings to keep storage clean.
        let filtered = settings.filter { $0.value.requiresAudioTap }
        guard let data = try? JSONEncoder().encode(filtered) else { return }
        defaults().set(data, forKey: storageKey)
    }
}
