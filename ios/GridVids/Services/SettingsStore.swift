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

enum ScrollDirection: String, Codable, Sendable {
    case up
    case down

    var toggled: ScrollDirection {
        self == .up ? .down : .up
    }

    var label: String {
        self == .up ? "Up" : "Down"
    }

    var systemImage: String {
        self == .up ? "arrow.up" : "arrow.down"
    }
}

final class SettingsStore {
    static let swapIntervalOptions: [Double] = [0, 2, 3, 5, 8, 10, 15]
    static let defaultSwapInterval: Double = 10.0

    static let scrollSpeedOptions: [(label: String, value: Double)] = [
        ("Slow", 45.0),
        ("Medium", 85.0),
        ("Fast", 140.0),
        ("Turbo", 210.0)
    ]
    static let defaultScrollSpeed: Double = 85.0

    private enum Keys {
        static let lastSource = "gridvids.lastSource"
        static let swapIntervalSeconds = "gridvids.swapIntervalSeconds"
        static let isMuted = "gridvids.isMuted"
        static let gridLayout = "gridvids.gridLayout"
        static let isAutoGridSwapEnabled = "gridvids.isAutoGridSwapEnabled"
        static let isScrollModeEnabled = "gridvids.isScrollModeEnabled"
        static let scrollSpeed = "gridvids.scrollSpeed"
        static let scrollDirection = "gridvids.scrollDirection"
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
            guard defaults.object(forKey: Keys.swapIntervalSeconds) != nil else {
                return Self.defaultSwapInterval
            }
            let stored = defaults.double(forKey: Keys.swapIntervalSeconds)
            if stored <= 0 { return 0 }
            return min(max(stored, 2.0), 15.0)
        }
        set {
            let clamped = newValue <= 0 ? 0 : min(max(newValue, 2.0), 15.0)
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

    var isScrollModeEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isScrollModeEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isScrollModeEnabled)
        }
    }

    var scrollSpeed: Double {
        get {
            let stored = defaults.double(forKey: Keys.scrollSpeed)
            guard stored >= 20.0 else { return Self.defaultScrollSpeed }
            return min(stored, 300.0)
        }
        set {
            let clamped = min(max(newValue, 20.0), 300.0)
            defaults.set(clamped, forKey: Keys.scrollSpeed)
        }
    }

    var scrollDirection: ScrollDirection {
        get {
            guard let raw = defaults.string(forKey: Keys.scrollDirection),
                  let dir = ScrollDirection(rawValue: raw) else {
                return .up
            }
            return dir
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.scrollDirection)
        }
    }
}
