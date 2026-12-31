import AppKit
import Carbon.HIToolbox

/// One system-wide key combination. macOS keeps the keys from the app in front.
@MainActor
final class HotKey {
    var onPress: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Returns false if macOS or another app already uses those keys.
    func set(code: UInt32, modifiers: UInt32) -> Bool {
        clear()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
                guard let me else { return noErr }
                let key = Unmanaged<HotKey>.fromOpaque(me).takeUnretainedValue()
                MainActor.assumeIsolated { key.onPress() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        guard !Self.isSystem(code: code, modifiers: modifiers) else { return false }
        return RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: 0x4C534E50, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref) == noErr
    }

    func clear() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    /// Shortcuts macOS has switched on for itself, such as Spotlight's.
    private static func isSystem(code: UInt32, modifiers: UInt32) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && ($0[kHISymbolicHotKeyCode] as? Int).map(UInt32.init(truncatingIfNeeded:)) == code
                && ($0[kHISymbolicHotKeyModifiers] as? Int).map(UInt32.init(truncatingIfNeeded:)) == modifiers
        }
    }
}
