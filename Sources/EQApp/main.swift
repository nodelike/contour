import AppKit

// Top-level code runs on the main thread; `run()` retains the delegate for the app's lifetime.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // Menu-bar only, matching `LSUIElement` for unbundled runs.
    app.setActivationPolicy(.accessory)
    app.run()
}
