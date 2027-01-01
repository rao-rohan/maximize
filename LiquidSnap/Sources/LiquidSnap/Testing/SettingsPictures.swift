import AppKit
import SwiftUI

/// Shows each settings page on its own and has the system take its picture, for the test run.
@MainActor
enum SettingsPictures {
    static func take() async {
        guard let folder = CommandLine.arguments.last else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let model = SettingsModel(.init())
        func shoot(_ window: NSWindow, _ name: String) async {
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(700))
            _ = try? await Tool.run("/usr/sbin/screencapture", ["-x", "-o", "-l", "\(window.windowNumber)", "\(folder)/\(name).png"])
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
        window.setContentSize(CGSize(width: 740, height: 560))
        for page in SettingsModel.Page.allCases { model.page = page; await shoot(window, page.rawValue) }
        window.orderOut(nil)
        await shoot(NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(model: model) {})), "welcome")
    }
}
