import AppKit
import CoreAudio
import CoreLocation
import CoreWLAN
import EventKit
import IOKit.ps
import SnapCore

/// One line in a menu bar drip, with an optional button.
struct InfoLine {
    let text: String
    var detail: String?
    var button: String?
    var action: @MainActor () -> Void = {}
}

/// What there is to say about macOS's own menu bar icons. Asked for only when shown.
@MainActor
final class SystemInfo: NSObject, CLLocationManagerDelegate {
    var secondZone: String?
    /// Called when a permission was answered or something was switched, so the drip is out of date.
    var onChange: () -> Void = {}
    private lazy var calendar = EKEventStore()
    private lazy var location: CLLocationManager = { let m = CLLocationManager(); m.delegate = self; return m }()

    func lines(for icon: BarIcon) async -> [InfoLine] {
        switch icon {
        case .battery: await battery()
        case .clock: await clock()
        case .sound: await sound()
        case .wifi: wifi()
        case .nowPlaying: await song()
        }
    }

    /// The short version for the drip at the side: the song, the battery and the next meeting.
    func summary() async -> [InfoLine] {
        var all = await song()
        if let b = await battery().first, Self.batteryState() != nil { all.append(b) }
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess, let m = await clock().first { all.append(m) }
        return all
    }

    /// macOS ends an app that asks for something its Info.plist doesn't explain.
    private func explains(_ key: String) -> Bool { Bundle.main.object(forInfoDictionaryKey: key) != nil }

    private static func span(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    // MARK: Battery

    private struct Battery: Sendable { var isCharging: Bool; var isPlugged: Bool; var percent: Int; var minutes: Int }

    nonisolated private static func batteryState() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any], d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            return Battery(isCharging: charging, isPlugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue, percent: d[kIOPSCurrentCapacityKey] as? Int ?? 0,
                           minutes: d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1)
        }
        return nil
    }

    /// How much the battery holds of what it held when new, in percent.
    nonisolated private static func health() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        func value(_ key: String) -> Int? { IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int }
        guard let design = value("DesignCapacity"), design > 0, let now = value("AppleRawMaxCapacity") ?? value("NominalChargeCapacity") else { return nil }
        return min(100, Int((Double(now) / Double(design) * 100).rounded()))
    }

    private func battery() async -> [InfoLine] {
        guard let b = await Task.detached(operation: { Self.batteryState() }).value else { return [InfoLine(text: String(localized: "This Mac has no battery"))] }
        if b.isPlugged {
            let text = !b.isCharging ? String(localized: "Plugged in, \(b.percent)%") : b.minutes > 0 ? String(localized: "Full in \(Self.span(b.minutes))") : String(localized: "Charging, \(b.percent)%")
            return [InfoLine(text: text, detail: Self.health().map { String(localized: "Battery health: \($0)%") })]
        }
        let app = await hungriest()
        return [InfoLine(text: b.minutes > 0 ? String(localized: "\(Self.span(b.minutes)) left") : "\(b.percent)%", detail: app.map { String(localized: "\($0) uses the most") })]
    }

    private func hungriest() async -> String? {
        // The first sample of `top` has no power figures yet.
        guard let out = try? await Tool.run("/usr/bin/top", ["-l", "2", "-s", "1", "-n", "8", "-o", "power", "-stats", "pid,power"]) else { return nil }
        for line in out.components(separatedBy: "\n").reversed().prefix(9).reversed() {
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let pid = pid_t(parts[0]), let power = Double(parts[1]), power > 0.5 else { continue }
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let name = app.localizedName { return name }
        }
        return nil
    }

    // MARK: Clock

    private func clock() async -> [InfoLine] {
        var lines: [InfoLine] = []
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            let store = calendar, now = Date()
            let events = store.events(matching: store.predicateForEvents(withStart: now, end: now.addingTimeInterval(36 * 3600), calendars: nil))
                .filter { !$0.isAllDay && $0.status != .canceled && $0.endDate > now }.sorted { $0.startDate < $1.startDate }
            if let next = events.first(where: { $0.startDate > now }) ?? events.first {
                let day = Calendar.current.isDateInToday(next.startDate) ? "" : String(localized: "tomorrow") + " "
                lines.append(InfoLine(text: next.title ?? String(localized: "Next event"), detail: day + next.startDate.formatted(date: .omitted, time: .shortened)))
            } else { lines.append(InfoLine(text: String(localized: "Nothing on your calendar until tomorrow night"))) }
        case .notDetermined where explains("NSCalendarsFullAccessUsageDescription"):
            lines.append(InfoLine(text: String(localized: "See your next meeting here"), button: String(localized: "Allow…")) { [weak self] in
                Task { @MainActor in _ = try? await self?.calendar.requestFullAccessToEvents(); self?.onChange() }
            })
        default: lines.append(InfoLine(text: Date().formatted(date: .complete, time: .omitted)))
        }
        if let id = secondZone, let zone = TimeZone(identifier: id) {
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = zone
            let city = id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id
            lines.append(InfoLine(text: city, detail: Date().formatted(style)))
        }
        return lines
    }

    // MARK: Sound

    private struct Output { let id: AudioDeviceID; let name: String }

    private static func property<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ initial: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain), value = initial, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) } == noErr ? value : nil
    }

    private static func outputs() -> (current: AudioDeviceID, all: [Output]) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain), size: UInt32 = 0
        AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids)
        let all = ids.compactMap { id -> Output? in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain), bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  property(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput, UInt32(0)) == 1,
                  let name = property(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, Unmanaged<CFString>?.none) ?? nil else { return nil }
            return Output(id: id, name: name.takeRetainedValue() as String)
        }
        return (property(system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioDeviceID(0)) ?? 0, all)
    }

    private func sound() async -> [InfoLine] {
        let (current, all) = Self.outputs()
        guard let now = all.first(where: { $0.id == current }) else { return [InfoLine(text: String(localized: "No sound output"))] }
        var lines = [InfoLine(text: now.name, detail: await buds(now.name))]
        for other in all where other.id != current {
            lines.append(InfoLine(text: other.name, button: String(localized: "Use")) { [weak self] in
                var id = other.id, address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
                self?.onChange()
            })
        }
        return lines
    }

    /// What is left in each earbud and the case, from the system's own report.
    private func buds(_ name: String) async -> String? {
        guard let out = try? await Tool.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]),
              let json = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let controllers = json["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        for c in controllers {
            for device in c["device_connected"] as? [[String: Any]] ?? [] {
                guard let info = device[name] as? [String: Any] else { continue }
                let parts = [("device_batteryLevelLeft", String(localized: "left")), ("device_batteryLevelRight", String(localized: "right")), ("device_batteryLevelCase", String(localized: "case")), ("device_batteryLevelMain", "")]
                let known = parts.compactMap { key, label in (info[key] as? String).map { label.isEmpty ? $0 : "\(label) \($0)" } }
                return known.isEmpty ? nil : known.joined(separator: ", ")
            }
        }
        return nil
    }

    // MARK: Wi-Fi

    private func wifi() -> [InfoLine] {
        guard let link = CWWiFiClient.shared().interface(), link.powerOn() else { return [InfoLine(text: String(localized: "Wi-Fi is off"))] }
        let strength = link.rssiValue()
        guard strength != 0 else { return [InfoLine(text: String(localized: "Not connected"))] }
        let words = switch Signal(dBm: strength) {
        case .strong: String(localized: "Strong signal")
        case .good: String(localized: "Good signal")
        case .weak: String(localized: "Weak signal")
        }
        if let name = link.ssid() { return [InfoLine(text: name, detail: words)] }
        // macOS treats the name of a network as a place.
        if location.authorizationStatus == .notDetermined, explains("NSLocationUsageDescription") {
            return [InfoLine(text: words), InfoLine(text: String(localized: "See the network’s name here"), button: String(localized: "Allow…")) { [weak self] in self?.location.requestWhenInUseAuthorization() }]
        }
        return [InfoLine(text: words)]
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        Task { @MainActor in self.onChange() }
    }

    // MARK: Music

    private func song() async -> [InfoLine] {
        guard let s = await Scripts.song() else { return [] }
        let left = Duration.seconds(s.left).formatted(.time(pattern: .minuteSecond))
        return [InfoLine(text: s.title, detail: (s.artist.isEmpty ? "" : s.artist + "  ") + "−\(left)", button: s.isPlaying ? String(localized: "Pause") : String(localized: "Play")) { [weak self] in
            Task { @MainActor in await Scripts.playPause(s); self?.onChange() }
        }]
    }
}
