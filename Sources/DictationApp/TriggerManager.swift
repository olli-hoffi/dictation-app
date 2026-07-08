import Foundation
import CoreGraphics
import AppKit

/// Semantic trigger events the rest of the app reacts to. The spike (M1) just logs these and
/// updates the menu-bar state; M2+ drives the real recording loop off them.
enum TriggerEvent: CustomStringConvertible {
    case toggle                      // configured mouse button consumed -> flip recording on/off
    case pttProvisional              // fn went down; audio should start immediately
    case pttConfirmed                // fn stayed down past the hold threshold -> real push-to-talk
    case pttEndedAsHold              // fn released after a hold -> finish dictation
    case pttEndedAsTap               // fn released before the threshold -> discard (it was a plain fn tap)
    case tapReenabled(String)        // watchdog re-enabled a tap after a timeout
    case tapEscalation(String)       // a tap failed repeatedly (> 3 / min)

    var description: String {
        switch self {
        case .toggle: return "toggle (middle-click)"
        case .pttProvisional: return "ptt provisional (fn down)"
        case .pttConfirmed: return "ptt confirmed (fn held)"
        case .pttEndedAsHold: return "ptt ended: HOLD (dictate)"
        case .pttEndedAsTap: return "ptt ended: TAP (ignore)"
        case .tapReenabled(let which): return "watchdog re-enabled \(which) tap"
        case .tapEscalation(let which): return "ESCALATION: \(which) tap failing repeatedly"
        }
    }
}

struct TriggerConfig {
    var mouseButtonNumber: Int64 = 2        // 2 = middle. 3/4 = side buttons.
    var holdThreshold: TimeInterval = 0.30  // fn down longer than this = hold, not a tap
    var consumeModifiedMouse: Bool = false  // never consume middle-click held with cmd/opt/ctrl/shift
    var enabled: Bool = true                // fail-open master switch (blocked/error states set false)
}

final class TriggerManager {
    var config = TriggerConfig()
    var onEvent: ((TriggerEvent) -> Void)?

    private var mouseTap: CFMachPort?
    private var mouseSource: CFRunLoopSource?
    private var fnTap: CFMachPort?
    private var fnSource: CFRunLoopSource?

    // fn threshold state (touched only on the main run loop)
    private var fnIsDown = false
    private var fnConfirmed = false
    private var pendingConfirm: DispatchWorkItem?

    // watchdog bookkeeping
    private var mouseFailures: [Date] = []
    private var fnFailures: [Date] = []

    // MARK: lifecycle

    /// Create both taps on the main run loop. Returns which taps failed to create (permission gaps).
    @discardableResult
    func start() -> (mouseOK: Bool, fnOK: Bool) {
        let ctx = Unmanaged.passUnretained(self).toOpaque()

        // Mouse tap: active, consumes the configured button.
        let mouseMask: CGEventMask =
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)
        mouseTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mouseMask, callback: mouseTapCallback, userInfo: ctx)
        if let mouseTap {
            mouseSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, mouseTap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), mouseSource, .commonModes)
            CGEvent.tapEnable(tap: mouseTap, enable: true)
        }

        // fn tap: listen-only, watches modifier changes.
        let fnMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)
        fnTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: fnMask, callback: fnTapCallback, userInfo: ctx)
        if let fnTap {
            fnSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, fnTap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), fnSource, .commonModes)
            CGEvent.tapEnable(tap: fnTap, enable: true)
        }

        return (mouseTap != nil, fnTap != nil)
    }

    func stop() {
        for src in [mouseSource, fnSource].compactMap({ $0 }) {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .commonModes)
        }
        for tap in [mouseTap, fnTap].compactMap({ $0 }) {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        mouseTap = nil; fnTap = nil; mouseSource = nil; fnSource = nil
    }

    // MARK: callback handlers (run on the main run loop)

    fileprivate func handleMouse(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenable(mouseTap, which: "mouse", failures: &mouseFailures)
            return nil
        }
        guard config.enabled else { return Unmanaged.passUnretained(event) }  // fail-open

        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        guard button == config.mouseButtonNumber else { return Unmanaged.passUnretained(event) }

        // Modifier passthrough: never eat a modified middle-click (e.g. cmd-middle = open in tab).
        let mods: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        if !event.flags.isDisjoint(with: mods) {
            return Unmanaged.passUnretained(event)
        }

        if type == .otherMouseDown {
            emit(.toggle)
        }
        // Consume both down and up of the configured button so no app sees a half-click.
        return nil
    }

    fileprivate func handleFn(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reenable(fnTap, which: "fn", failures: &fnFailures)
            return
        }
        guard config.enabled else { return }
        let down = event.flags.contains(.maskSecondaryFn)
        guard down != fnIsDown else { return }   // some other modifier changed, not fn
        fnIsDown = down
        if down { fnWentDown() } else { fnWentUp() }
    }

    // MARK: fn threshold

    private func fnWentDown() {
        fnConfirmed = false
        emit(.pttProvisional)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.fnIsDown else { return }
            self.fnConfirmed = true
            self.emit(.pttConfirmed)
        }
        pendingConfirm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + config.holdThreshold, execute: work)
    }

    private func fnWentUp() {
        pendingConfirm?.cancel()
        pendingConfirm = nil
        emit(fnConfirmed ? .pttEndedAsHold : .pttEndedAsTap)
        fnConfirmed = false
    }

    // MARK: watchdog

    private func reenable(_ tap: CFMachPort?, which: String, failures: inout [Date]) {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        let now = Date()
        failures.append(now)
        failures.removeAll { now.timeIntervalSince($0) > 60 }
        emit(.tapReenabled(which))
        if failures.count > 3 { emit(.tapEscalation(which)) }
    }

    private func emit(_ e: TriggerEvent) {
        onEvent?(e)
    }
}

// MARK: - C callbacks (cannot capture Swift context; recover self from userInfo)

private func mouseTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<TriggerManager>.fromOpaque(userInfo).takeUnretainedValue()
    return manager.handleMouse(type: type, event: event)
}

private func fnTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                           userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<TriggerManager>.fromOpaque(userInfo).takeUnretainedValue()
    manager.handleFn(type: type, event: event)
    return Unmanaged.passUnretained(event)   // listen-only: always pass through
}
