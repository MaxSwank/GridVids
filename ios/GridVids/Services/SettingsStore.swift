import Foundation

final class SettingsStore {
    static let swapIntervalOptions: [Double] = [3, 5, 8, 10, 15, 20, 30, 60]
    static let defaultSwapInterval: Double = 10.0

    private enum Keys {
        static let lastSource = "gridvids.lastSource"
        static let swapIntervalSeconds = "gridvids.swapIntervalSeconds"
        static let isMuted = "gridvids.isMuted"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var lastSource: VideoSource? {
        get {
            guard let data = defaults.data(forKey: Keys.lastSource) else { return nil }
            return try? JSONDecoder().decode(VideoSource.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.lastSource)
            } else {
                defaults.removeObject(forKey: Keys.lastSource)
            }
        }
    }

    var swapIntervalSeconds: Double {
        get {
            let stored = defaults.double(forKey: Keys.swapIntervalSeconds)
            return stored >= 2.0 ? stored : Self.defaultSwapInterval
        }
        set {
            let clamped = min(max(newValue, 2.0), 120.0)
            defaults.set(clamped, forKey: Keys.swapIntervalSeconds)
        }
    }

    var isMuted: Bool {
        get {
            if defaults.object(forKey: Keys.isMuted) == nil {
                return true
            }
            return defaults.bool(forKey: Keys.isMuted)
        }
        set {
            defaults.set(newValue, forKey: Keys.isMuted)
        }
    }
}
