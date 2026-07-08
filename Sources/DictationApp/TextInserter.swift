import Foundation
import AppKit
import Carbon.HIToolbox

/// Puts the transcript into the focused app (PRD "TextInserter"): snapshot the pasteboard, set the
/// text, post a synthetic Cmd+V, restore the pasteboard after the target app had time to read it.
///
/// Degradations (never errors): if a secure input field is active (password prompts, some
/// terminals) or the post-event permission is missing, the text stays on the clipboard and the
/// caller shows "press Cmd+V yourself". In those paths the pasteboard is NOT restored.
final class TextInserter {

    enum Outcome {
        case pasted
        case clipboardOnly(reason: String)
    }

    /// How long the target app gets to consume the paste before we restore the old pasteboard.
    private let restoreDelay: TimeInterval = 0.5

    func insert(_ text: String) -> Outcome {
        let pasteboard = NSPasteboard.general

        if IsSecureEventInputEnabled() {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return .clipboardOnly(reason: "secure input field active")
        }
        guard CGPreflightPostEventAccess() else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return .clipboardOnly(reason: "no post-event (Accessibility) permission")
        }

        let snapshot = snapshotPasteboard(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard postCmdV() else {
            // Event creation failed; leave the text in place for a manual paste.
            return .clipboardOnly(reason: "could not synthesize Cmd+V")
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            self.restorePasteboard(pasteboard, from: snapshot)
        }
        return .pasted
    }

    // MARK: pasteboard snapshot/restore

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) {
                    copy.setData(data, forType: type)
                }
            }
            return copy
        }
    }

    private func restorePasteboard(_ pasteboard: NSPasteboard, from snapshot: [NSPasteboardItem]) {
        pasteboard.clearContents()
        if !snapshot.isEmpty {
            pasteboard.writeObjects(snapshot)
        }
    }

    // MARK: synthetic paste

    private func postCmdV() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
