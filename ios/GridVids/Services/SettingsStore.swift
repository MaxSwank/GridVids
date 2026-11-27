import Foundation

enum GridLayout: Int, CaseIterable, Codable, Sendable {
    case twoByTwo = 2
    case threeByThree = 3

    var rows: Int { rawValue }
    var columns: Int { rawValue }
    var slotCount: Int { rows * columns }
    var label: String { "\(rows)×\(columns)" }

    var toggled: GridLayout {
        self == .twoByTwo ? .threeByThree : .twoByTwo
    }
}

final class SettingsStore {
    static let swapIntervalOptions: [Double] = [2, 3, 5, 8, 10, 15]
    static let defaultSwapInterval: Double = 10.0

    private enum Keys {
        static let lastSource = "gridvids.lastSource"
        static let swapIntervalSeconds = "gridvids.swapIntervalSeconds"
        static let isMuted = "gridvids.isMuted"
        static let gridLayout = "gridvids.gridLayout"
        static let isAutoGridSwapEnabled = "gridvids.isAutoGridSwapEnabled"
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
            guard stored >= 2.0 else { return Self.defaultSwapInterval }
            return min(stored, 15.0)
        }
        set {
            let clamped = min(max(newValue, 2.0), 15.0)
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

    var gridLayout: GridLayout {
        get {
            let raw = defaults.integer(forKey: Keys.gridLayout)
            return GridLayout(rawValue: raw) ?? .twoByTwo
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.gridLayout)
        }
    }

    var isAutoGridSwapEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isAutoGridSwapEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isAutoGridSwapEnabled)
        }
    }
}
