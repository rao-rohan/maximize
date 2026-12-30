import AppKit

@MainActor
private enum App {
    // NSApplication.delegate is weak; this keeps the controller alive.
    static let controller: any NSApplicationDelegate =
        CommandLine.arguments.contains("--e2e") ? E2EController() : SpikeController()

    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(CommandLine.arguments.contains("--e2e") ? .accessory : .regular)
        app.delegate = controller
        app.run()
    }
}

MainActor.assumeIsolated { App.run() }
