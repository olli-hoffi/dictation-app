import AppKit

// Menu-bar only agent (LSUIElement is set in Info.plist; .accessory keeps it out of the Dock when
// run unbundled too). The AppDelegate must be retained for the lifetime of the run loop.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
