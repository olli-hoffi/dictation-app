import AppKit
import SwiftUI

/// The floating pill (M6; redesigned in v2 as a chibi baby-elephant character). A small always-on-top
/// panel at the bottom center of the screen, visible while recording ("Ganz Ohr…") and processing
/// ("Denkt nach…"), invisible otherwise. Never takes focus, never takes clicks; the menu-bar icon
/// and the macOS orange mic dot stay the authoritative signals. The character + voice-reactive ring
/// live in `ElephantIndicatorView` (SwiftUI); this class owns the panel shell and shows/hides it.
final class FloatingIndicator {

    enum Mode: Equatable {
        case hidden
        case recording
        case processing
    }

    private let panel: NSPanel
    private let model = IndicatorModel()
    private var mode: Mode = .hidden

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 56),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // The SwiftUI pill provides its own blurred capsule background; the panel stays clear. The
        // hosting view fills the panel and centers the pill (non-activating, so it never takes focus).
        let host = NSHostingView(rootView:
            ElephantIndicatorView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity))
        host.frame = panel.contentView!.bounds
        host.autoresizingMask = [.width, .height]
        panel.contentView!.addSubview(host)
    }

    func show(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        model.mode = mode
        switch mode {
        case .hidden:
            panel.animator().alphaValue = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                if self?.mode == .hidden { self?.panel.orderOut(nil) }
            }
        case .recording, .processing:
            present()
        }
    }

    /// Feed the current smoothed mic level (0...1) to the voice-reactive ring.
    func level(_ v: Float) {
        model.level = CGFloat(max(0, min(1, v)))
    }

    private func present() {
        // Bottom center of the screen the user is working on (where the mouse is).
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main
        if let screen {
            let visible = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                         y: visible.minY + 44))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.animator().alphaValue = 1
    }
}
