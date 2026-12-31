import AppKit

@MainActor
private enum App {
    // NSApplication.delegate is weak; this keeps the controller alive.
    static let controller: any NSApplicationDelegate =
        CommandLine.arguments.contains { $0.hasPrefix("--drive") } ? DemoDriver() : AppController()

    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        app.run()
    }
}

MainActor.assumeIsolated { App.run() }
