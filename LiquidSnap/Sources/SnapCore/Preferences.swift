import Foundation

public enum Look: String, Codable, CaseIterable, Sendable { case liquid, clear, frosted, smoke, paper, solid }

public enum NameDisplay: String, Codable, CaseIterable, Sendable { case hover, always, never }

/// Everything the user can switch. Saved as JSON.
public struct Preferences: Codable, Equatable, Sendable {
    public var look = Look.liquid
    public var shortcut = Shortcut.doubleTap(.option)
    public var joinWindows = true
    public var dockOnRest = true
    public var dockDelay = 0.25
    public var dockMinimized = true
    public var dropIntoWindows = false
    public var putWindowBack = true
    /// 0 goes by the display's size.
    public var joinLimit = 0
    public var melt = true
    public var frameName = NameDisplay.hover
    public var catchScreenshots = false
    public var catchAirDrops = false
    public var extraShelfFolder: String?
    public var edgeIsLeft = true
    public var edgeDelay = 0.25
    public var peek = true
    public var skipThumbnail = false
    public var framesAtEdge = true
    public var dropIntoFolders = true
    public var folderDelay = 0.35
    public var rememberPlaces = true
    public var sameKindFirst = false
    public var newFolders = true
    public var takeFilesOut = true
    public var editFiles = true
    public var barOnRest = true
    public var barDelay = 0.4
    public var barApps = false
    /// "off", "left" or "right".
    public var barEdge = "off"
    public var barIconsOwn = true
    public var barNames = false
    /// A time zone's identifier.
    public var secondZone: String?
    /// 0 keeps everything.
    public var trashAfterDays = 0

    public init() {}

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// Reads saved settings. Anything missing, as after an update, or unreadable keeps its default.
    public init(saved: Data?) {
        self.init()
        let decode = { (d: Data) in try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
        guard let saved, let old = decode(saved), var all = decode(encoded()) else { return }
        for (key, value) in old {
            let previous = all[key]
            all[key] = value
            let data = try? JSONSerialization.data(withJSONObject: all)
            if let data, let next = try? JSONDecoder().decode(Self.self, from: data) { self = next } else { all[key] = previous }
            // Unknown keys decode fine and are simply ignored.
        }
    }
}
