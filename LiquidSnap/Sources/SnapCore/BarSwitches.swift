import Foundation

/// The list in which macOS 26 and later keep a switch for each app's menu bar icon. Apple doesn't
/// document it, so everything but the switches is handed back exactly as it was read, and a list
/// that looks different from what is known here isn't touched at all.
///
/// The list goes owner, entry, owner, entry. An owner is `{bundle: {_0: id}}`, or
/// `{adhocBinary: {_0: {relative: file URL}}}` for a program outside any app.
public struct BarSwitches {
    private var list: [Any]
    private var places: [String: Int] = [:]

    public init?(_ data: Data) {
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any], list.count.isMultiple(of: 2) else { return nil }
        self.list = list
        for i in stride(from: 0, to: list.count, by: 2) {
            guard let entry = list[i + 1] as? [String: Any] else { return nil }
            if let owner = Self.owner(list[i]), entry["isAllowed"] is Bool { places[owner] = i + 1 }
        }
    }

    /// How an app is named here: by its identifier, or by where it is if it has none.
    public static func owner(id: String?, file: URL?) -> String? { id ?? file.map(path) }

    /// Nil if macOS has no switch for it, as for its own icons.
    public func isOn(_ owner: String) -> Bool? { places[owner].flatMap { (list[$0] as? [String: Any])?["isAllowed"] as? Bool } }

    public mutating func set(_ owner: String, on: Bool) {
        guard let i = places[owner], var entry = list[i] as? [String: Any] else { return }
        entry["isAllowed"] = on
        list[i] = entry
    }

    public var data: Data? { try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) }

    private static func owner(_ key: Any) -> String? {
        guard let key = key as? [String: Any] else { return nil }
        if let id = (key["bundle"] as? [String: Any])?["_0"] as? String { return id }
        let file = (key["adhocBinary"] as? [String: Any])?["_0"] as? [String: Any]
        return (file?["relative"] as? String).flatMap(URL.init(string:)).map(path)
    }
    /// macOS writes /private/tmp where apps say /tmp.
    private static func path(_ url: URL) -> String {
        let p = url.path
        return ["/private/tmp/", "/private/var/", "/private/etc/"].contains(where: p.hasPrefix) ? String(p.dropFirst("/private".count)) : p
    }
}
