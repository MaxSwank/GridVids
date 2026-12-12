import Foundation

enum GridLayout: String, CaseIterable, Codable, Sendable {
    case oneByOne = "1x1"
    case twoByTwo = "2x2"
    case twoByFour = "2x4"
    case threeByTwo = "3x2"
    case threeByThree = "3x3"
    case threeBySix = "3x6"
    case fourByThree = "4x3"
    case fourByEight = "4x8"
    case fiveByFour = "5x4"

    var rows: Int {
        switch self {
        case .oneByOne: return 1
        case .twoByTwo: return 2
        case .twoByFour: return 2
        case .threeByTwo: return 3
        case .threeByThree: return 3
        case .threeBySix: return 3
        case .fourByThree: return 4
        case .fourByEight: return 4
        case .fiveByFour: return 5
        }
    }

    var columns: Int {
        switch self {
        case .oneByOne: return 1
        case .twoByTwo: return 2
        case .twoByFour: return 4
        case .threeByTwo: return 2
        case .threeByThree: return 3
        case .threeBySix: return 6
        case .fourByThree: return 3
        case .fourByEight: return 8
        case .fiveByFour: return 4
        }
    }

    var slotCount: Int { rows * columns }
    var label: String { "\(rows)×\(columns)" }

    var systemImage: String {
        switch self {
        case .oneByOne: return "square"
        case .twoByTwo: return "square.grid.2x2"
        default: return "square.grid.3x3"
        }
    }

    var next: GridLayout {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .twoByTwo }
        return all[(idx + 1) % all.count]
    }
}

enum ScrollDirection: String, CaseIterable, Codable, Sendable {
    case up
    case down
    case left
    case right

    var isHorizontal: Bool {
        self == .left || self == .right
    }

    var isPositiveDirection: Bool {
        self == .down || self == .right
    }

    var label: String {
        switch self {
        case .up: return "Up"
        case .down: return "Down"
        case .left: return "Left"
        case .right: return "Right"
        }
    }

    var systemImage: String {
        switch self {
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        }
    }
}

enum VerticalSwipeGestureMode: String, CaseIterable, Codable, Sendable {
    case off
    case scrollSpeed
    case volume

    var label: String {
        switch self {
        case .off: return "Off"
        case .scrollSpeed: return "Scroll Speed"
        case .volume: return "Volume Control"
        }
    }
}

enum HorizontalSwipeGestureMode: String, CaseIterable, Codable, Sendable {
    case scrub
    case none

    var label: String {
        switch self {
        case .scrub: return "Scrub"
        case .none: return "None"
        }
    }
}

enum LongPressGestureMode: String, CaseIterable, Codable, Sendable {
    case zoomFullScreen
    case none

    var label: String {
        switch self {
        case .zoomFullScreen: return "Zoom to Full Screen"
        case .none: return "None"
        }
    }
}

final class SettingsStore {
    static let swapIntervalOptions: [Double] = [0, 2, 3, 5, 8, 10, 15]
    static let defaultSwapInterval: Double = 10.0

    static let scrollSpeedOptions: [(label: String, value: Double)] = [
        ("Slow", 28.0),
        ("Medium", 85.0),
        ("Fast", 140.0),
        ("Turbo", 210.0)
    ]
    static let defaultScrollSpeed: Double = 85.0

    static let stackDelayOptions: [Double] = [2.0, 5.0, 8.0, 10.0]
    static let defaultStackDelay: Double = 2.0

    private enum Keys {
        static let lastSource = "gridvids.lastSource"
        static let swapIntervalSeconds = "gridvids.swapIntervalSeconds"
        static let isMuted = "gridvids.isMuted"
        static let gridLayout = "gridvids.gridLayout"
        static let isAutoGridSwapEnabled = "gridvids.isAutoGridSwapEnabled"
        static let isScrollModeEnabled = "gridvids.isScrollModeEnabled"
        static let scrollSpeed = "gridvids.scrollSpeed"
        static let scrollDirection = "gridvids.scrollDirection"
        static let isSloMoEnabled = "gridvids.isSloMoEnabled"
        static let isFitModeEnabled = "gridvids.isFitModeEnabled"
        static let isStackModeEnabled = "gridvids.isStackModeEnabled"
        static let stackDelaySeconds = "gridvids.stackDelaySeconds"
        static let leftSwipeGestureMode = "gridvids.verticalSwipeGestureMode"
        static let rightSwipeGestureMode = "gridvids.rightSwipeGestureMode"
        static let horizontalSwipeGestureMode = "gridvids.horizontalSwipeGestureMode"
        static let longPressGestureMode = "gridvids.longPressGestureMode"
        static let isPinchToZoomEnabled = "gridvids.isPinchToZoomEnabled"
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
            if let rawString = defaults.string(forKey: Keys.gridLayout),
               let layout = GridLayout(rawValue: rawString) {
                return layout
            }
            let legacyInt = defaults.integer(forKey: Keys.gridLayout)
            if legacyInt == 3 { return .threeByThree }
            return .twoByTwo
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

    var isSloMoEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isSloMoEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isSloMoEnabled)
        }
    }

    var isFitModeEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isFitModeEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isFitModeEnabled)
        }
    }

    var isStackModeEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isStackModeEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isStackModeEnabled)
        }
    }

    var stackDelaySeconds: Double {
        get {
            guard defaults.object(forKey: Keys.stackDelaySeconds) != nil else {
                return Self.defaultStackDelay
            }
            let stored = defaults.double(forKey: Keys.stackDelaySeconds)
            return min(max(stored, 0.5), 10.0)
        }
        set {
            let clamped = min(max(newValue, 0.5), 10.0)
            defaults.set(clamped, forKey: Keys.stackDelaySeconds)
        }
    }

    var leftSwipeGestureMode: VerticalSwipeGestureMode {
        get {
            guard let raw = defaults.string(forKey: Keys.leftSwipeGestureMode),
                  let mode = VerticalSwipeGestureMode(rawValue: raw) else {
                return .scrollSpeed
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.leftSwipeGestureMode)
        }
    }

    var rightSwipeGestureMode: VerticalSwipeGestureMode {
        get {
            guard let raw = defaults.string(forKey: Keys.rightSwipeGestureMode),
                  let mode = VerticalSwipeGestureMode(rawValue: raw) else {
                return .volume
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.rightSwipeGestureMode)
        }
    }

    var horizontalSwipeGestureMode: HorizontalSwipeGestureMode {
        get {
            guard let raw = defaults.string(forKey: Keys.horizontalSwipeGestureMode),
                  let mode = HorizontalSwipeGestureMode(rawValue: raw) else {
                return .scrub
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.horizontalSwipeGestureMode)
        }
    }

    var longPressGestureMode: LongPressGestureMode {
        get {
            guard let raw = defaults.string(forKey: Keys.longPressGestureMode),
                  let mode = LongPressGestureMode(rawValue: raw) else {
                return .zoomFullScreen
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.longPressGestureMode)
        }
    }

    var isPinchToZoomEnabled: Bool {
        get {
            defaults.bool(forKey: Keys.isPinchToZoomEnabled)
        }
        set {
            defaults.set(newValue, forKey: Keys.isPinchToZoomEnabled)
        }
    }
}
