import AppKit

@MainActor
private enum App {
    // NSApplication.delegate is weak; this keeps the controller alive.
    static let controller: any NSApplicationDelegate = {
        #if DRIVE
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--drive") }) { return DemoDriver() }
        #endif
        return AppController()
    }()

    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        app.run()
    }
}

MainActor.assumeIsolated { App.run() }
