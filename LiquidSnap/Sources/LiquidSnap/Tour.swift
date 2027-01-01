import AppKit
import SnapCore

/// Says how to try each thing that is switched on, one at a time.
@MainActor
enum Tour {
    static func start(_ preferences: Preferences) { show(steps(preferences)[...], preferences.look) }

    private static func steps(_ p: Preferences) -> [String] {
        let all: [(Bool, String)] = [
            (p.joinWindows, String(localized: "Drag a window close to another until the glass between them connects, then let go.")),
            (p.dockOnRest, String(localized: "Rest on an app in the Dock to see its windows.")),
            (p.dropIntoWindows, String(localized: "Take a file to an app in the Dock, steer into one of its windows, and let go there.")),
            (p.dropIntoFolders, String(localized: "Hold a file over a folder and steer through its columns.")),
            (p.editFiles, String(localized: "Point at a file and use the shortcut. Your own file is never written over.")),
            (p.catchScreenshots, String(localized: "Take a screenshot, then rest on the edge of the screen where it went.")),
            (p.barOnRest, String(localized: "Rest on the clock in the menu bar.")),
        ]
        return all.filter { $0.0 }.map { $0.1 }
    }

    private static func show(_ steps: ArraySlice<String>, _ look: Look) {
        guard let step = steps.first else { return }
        let rest = steps.dropFirst()
        var actions: [(String, @MainActor () -> Void)] = []
        if !rest.isEmpty { actions.append((String(localized: "Next"), { show(rest, look) })) }
        actions.append((String(localized: "Done"), {}))
        Note.show(step, look: look, actions: actions, seconds: 120, widest: 620)
    }
}
