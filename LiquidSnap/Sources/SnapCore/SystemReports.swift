import Foundation

/// What the battery is doing, from the system's description of it.
public enum BatteryState: Equatable, Sendable {
    case full(percent: Int), charging(percent: Int), fullIn(minutes: Int)
    case left(minutes: Int), onBattery(percent: Int)

    /// - Parameters: minutes are zero or less while the system is still working them out.
    public init(percent: Int, isPluggedIn: Bool, isCharging: Bool, minutesToFull: Int, minutesToEmpty: Int) {
        if isPluggedIn {
            self = !isCharging ? .full(percent: percent) : minutesToFull > 0 ? .fullIn(minutes: minutesToFull) : .charging(percent: percent)
        } else {
            self = minutesToEmpty > 0 ? .left(minutes: minutesToEmpty) : .onBattery(percent: percent)
        }
    }

    public var isPluggedIn: Bool {
        switch self {
        case .full, .charging, .fullIn: true
        case .left, .onBattery: false
        }
    }

    /// How much the battery holds of what it held when new, in percent.
    public static func health(now: Int, new: Int) -> Int? {
        new > 0 && now > 0 ? min(100, Int((Double(now) / Double(new) * 100).rounded())) : nil
    }
}

/// What is left in a pair of earbuds and their case, from `system_profiler SPBluetoothDataType -json`.
public struct BudLevels: Equatable, Sendable {
    public var left, right, box, whole: String?

    /// Nil unless a connected device has that name and says how full it is.
    public init?(report: Data, device name: String) {
        guard let json = try? JSONSerialization.jsonObject(with: report) as? [String: Any],
              let controllers = json["SPBluetoothDataType"] as? [[String: Any]],
              let info = controllers.lazy.flatMap({ $0["device_connected"] as? [[String: Any]] ?? [] }).compactMap({ $0[name] as? [String: Any] }).first
        else { return nil }
        left = info["device_batteryLevelLeft"] as? String
        right = info["device_batteryLevelRight"] as? String
        box = info["device_batteryLevelCase"] as? String
        whole = info["device_batteryLevelMain"] as? String
        if left == nil, right == nil, box == nil, whole == nil { return nil }
    }
}

/// The processes that use the most power, from `top -l 2 -stats pid,power`.
public enum PowerReport {
    /// Only the last sample counts: the first has no figures yet. `top` can mark a process with a
    /// sign after its number.
    public static func hungriest(in report: String) -> [Int32] {
        let lines = report.split(separator: "\n").map { $0.split(separator: " ") }
        guard let header = lines.lastIndex(where: { $0.first == "PID" }) else { return [] }
        return lines[(header + 1)...].compactMap { parts in
            guard parts.count >= 2, let pid = Int32(parts[0].prefix(while: \.isNumber)), let power = Double(parts[1]), power > 0.5 else { return nil }
            return pid
        }
    }
}
