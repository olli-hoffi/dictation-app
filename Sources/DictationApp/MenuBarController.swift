import AppKit

/// The menu-bar face of the app. Shows the live state, the last trigger event, the last dictation
/// timing (the M2 exit number), and the permission status with deep-links. Icon polish is M3.
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let stateItem = NSMenuItem(title: "State: idle", action: nil, keyEquivalent: "")
    private let logItem = NSMenuItem(title: "Last event: (none)", action: nil, keyEquivalent: "")
    private let timingItem = NSMenuItem(title: "Last dictation: (none)", action: nil, keyEquivalent: "")
    private let permItem = NSMenuItem(title: "Permissions: checking…", action: nil, keyEquivalent: "")

    var onQuit: (() -> Void)?
    var onRecheckPermissions: (() -> Void)?
    var onOpenInputMonitoring: (() -> Void)?
    var onOpenAccessibility: (() -> Void)?
    var onOpenMicrophone: (() -> Void)?
    var onCopyLastTranscript: (() -> Void)?
    var onRetryLast: (() -> Void)?
    var onMenuOpened: (() -> Void)?
    var onToggleCleanup: (() -> Void)?
    var onToggleQuality: (() -> Void)?
    var onToggleFastMode: (() -> Void)?
    var onCopyHistoryText: ((String) -> Void)?
    var onDeleteHistory: (() -> Void)?
    var onOpenConfigFile: (() -> Void)?
    var onOpenSnippetsFile: (() -> Void)?
    var onShowOnboarding: (() -> Void)?
    var onToggleLoginItem: (() -> Void)?

    private var loginItem: NSMenuItem!

    private var cleanupItem: NSMenuItem!
    private var qualityItem: NSMenuItem!
    private var fastModeItem: NSMenuItem!
    private var historyItem: NSMenuItem!

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configure()
    }

    private func configure() {
        setSymbol("mic")
        let menu = NSMenu()
        for item in [stateItem, logItem, timingItem] { item.isEnabled = false; menu.addItem(item) }
        // Bridge until the M5 history: puts the most recent dictation back on the clipboard
        // (the paste flow restores the previous clipboard 0.5 s after inserting).
        menu.addItem(actionItem("Copy last transcript", #selector(copyLast)))
        // Recovery path (PRD error table): re-run ASR on the crash-net CAF after an ASR error.
        menu.addItem(actionItem("Re-process last recording", #selector(retryLast)))
        menu.addItem(.separator())
        // M4: LLM cleanup on/off + fast/quality model switch (checkmarks show the live state).
        cleanupItem = actionItem("LLM cleanup", #selector(toggleCleanup))
        qualityItem = actionItem("Quality model (qwen3:30b)", #selector(toggleQuality))
        menu.addItem(cleanupItem)
        menu.addItem(qualityItem)
        // v2: optional Parakeet speed engine (off by default; WhisperKit is the accuracy default).
        fastModeItem = actionItem("Fast mode (Parakeet)", #selector(toggleFastMode))
        menu.addItem(fastModeItem)
        menu.addItem(.separator())
        // M5: history (click an entry to copy it) + the two editable config files.
        historyItem = NSMenuItem(title: "History", action: nil, keyEquivalent: "")
        historyItem.submenu = NSMenu()
        menu.addItem(historyItem)
        menu.addItem(actionItem("Open config file…", #selector(openConfig)))
        menu.addItem(actionItem("Open snippets file…", #selector(openSnippets)))
        menu.addItem(.separator())
        menu.delegate = self
        permItem.isEnabled = false
        menu.addItem(permItem)
        menu.addItem(actionItem("Permissions setup…", #selector(showOnboarding)))
        menu.addItem(actionItem("Open Microphone settings…", #selector(openMic)))
        menu.addItem(actionItem("Open Input Monitoring settings…", #selector(openIM)))
        menu.addItem(actionItem("Open Accessibility settings…", #selector(openAX)))
        menu.addItem(actionItem("Re-check permissions", #selector(recheck)))
        menu.addItem(.separator())
        loginItem = actionItem("Start at login", #selector(toggleLogin))
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(actionItem("Quit Dictation OS", #selector(quit), key: "q"))
        statusItem.menu = menu
    }

    private func actionItem(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func quit() { onQuit?() }
    @objc private func recheck() { onRecheckPermissions?() }
    @objc private func openIM() { onOpenInputMonitoring?() }
    @objc private func openAX() { onOpenAccessibility?() }
    @objc private func openMic() { onOpenMicrophone?() }
    @objc private func copyLast() { onCopyLastTranscript?() }
    @objc private func retryLast() { onRetryLast?() }
    @objc private func toggleCleanup() { onToggleCleanup?() }
    @objc private func toggleQuality() { onToggleQuality?() }
    @objc private func toggleFastMode() { onToggleFastMode?() }
    @objc private func openConfig() { onOpenConfigFile?() }
    @objc private func openSnippets() { onOpenSnippetsFile?() }
    @objc private func deleteHistory() { onDeleteHistory?() }
    @objc private func showOnboarding() { onShowOnboarding?() }
    @objc private func toggleLogin() { onToggleLoginItem?() }

    func setLoginItem(enabled: Bool) {
        loginItem.state = enabled ? .on : .off
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        if let text = sender.representedObject as? String {
            onCopyHistoryText?(text)
        }
    }

    private func setSymbol(_ symbol: String) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Dictation OS")
        button.image?.isTemplate = true
    }

    // MARK: updates (call on main thread)

    func setState(_ state: String, symbol: String) {
        stateItem.title = "State: \(state)"
        setSymbol(symbol)
    }

    func setLastEvent(_ text: String) {
        logItem.title = "Last event: \(text)"
    }

    func setTiming(_ text: String) {
        timingItem.title = "Last dictation: \(text)"
    }

    func setCleanup(enabled: Bool, quality: Bool, available: Bool) {
        cleanupItem.state = enabled ? .on : .off
        cleanupItem.title = available ? "LLM cleanup" : "LLM cleanup (Ollama offline)"
        qualityItem.state = quality ? .on : .off
    }

    func setFastMode(on: Bool) {
        fastModeItem.state = on ? .on : .off
    }

    /// Rebuild the History submenu: (display title, full text to copy) pairs, newest first.
    func setHistory(_ entries: [(title: String, text: String)]) {
        let submenu = historyItem.submenu ?? NSMenu()
        submenu.removeAllItems()
        if entries.isEmpty {
            let empty = NSMenuItem(title: "(no dictations yet)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: #selector(copyHistoryEntry(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.text
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let delete = NSMenuItem(title: "Delete history…", action: #selector(deleteHistory), keyEquivalent: "")
        delete.target = self
        submenu.addItem(delete)
        historyItem.submenu = submenu
    }

    func setPermissions(_ status: PermissionStatus) {
        let mic = status.microphone ? "✓" : "✗"
        let im = status.inputMonitoring ? "✓" : "✗"
        let ax = status.accessibility ? "✓" : "✗"
        permItem.title = "Perms — Mic \(mic)   Input Monitoring \(im)   Accessibility \(ax)"
    }
}

extension MenuBarController: NSMenuDelegate {
    // Opening the menu is one of the PRD's permission re-check points.
    func menuWillOpen(_ menu: NSMenu) {
        onMenuOpened?()
    }
}
