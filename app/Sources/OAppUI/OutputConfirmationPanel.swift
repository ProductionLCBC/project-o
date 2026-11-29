// OAppUI — Spec 10 §11, "An output on the app's own screen (S3)": the
// confirmation above the outputs on that screen (Area 17).

import AppKit
import OApp
import OCore

/// Spec 10 §11 — "When the app sends an edit, from this window or the command
/// bar, that puts an output on the screen holding its window, the output covers
/// the window, and the app then shows a confirmation above everything on that
/// screen, one window level above the outputs: "Keep this screen as output 2?
/// Reverting in 15 s. Press ⌃⌥⌘⎋ at any time to take outputs off this
/// screen." Revert is its default, on Return and on Escape; Keep needs a
/// click". A panel that takes keys; the decisions are `OutputConfirmation`'s.
@MainActor
final class OutputConfirmationPanel: NSObject {
    private var confirmation: OutputConfirmation
    private let clock: any AppClock
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private var tick: (any ClockTask)?
    private let onEnd: (OutputConfirmation.Ending, Sending?, [String: JSONValue]) -> Void

    init(confirmation: OutputConfirmation, screen: NSScreen, clock: any AppClock,
         onEnd: @escaping (OutputConfirmation.Ending, Sending?, [String: JSONValue]) -> Void) {
        self.confirmation = confirmation
        self.clock = clock
        self.onEnd = onEnd
        let size = NSSize(width: 520, height: 132)
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        panel = KeyPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        panel.level = OutputLevels.aboveOutputs
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.backgroundColor = Palette.panel
        panel.titleVisibility = .hidden
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = Palette.text
        label.frame = NSRect(x: 20, y: 52, width: size.width - 40, height: 60)
        let revert = NSButton(title: Strings.text(.confirmRevert), target: self, action: #selector(revertPressed))
        revert.keyEquivalent = "\r"
        revert.frame = NSRect(x: size.width - 120, y: 14, width: 100, height: 28)
        let keep = NSButton(title: Strings.text(.confirmKeep), target: self, action: #selector(keepPressed))
        keep.frame = NSRect(x: size.width - 230, y: 14, width: 100, height: 28)
        for view in [label, keep, revert] as [NSView] { panel.contentView?.addSubview(view) }
        (panel as? KeyPanel)?.onEscape = { [weak self] in self?.end(.revert) }
        update()
    }

    func show() {
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        schedule()
    }

    private func schedule() {
        tick = clock.after(1) { [weak self] in
            guard let self else { return }
            if self.confirmation.secondsLeft(now: self.clock.now) == 0 {
                self.end(.timedOut)
            } else {
                self.update()
                self.schedule()
            }
        }
    }

    private func update() {
        label.stringValue = Strings.text(.confirmKeepScreen, confirmation.output, confirmation.secondsLeft(now: clock.now))
        panel.setAccessibilityLabel(label.stringValue)
    }

    @objc private func revertPressed() { end(.revert) }
    @objc private func keepPressed() { end(.keep) }

    private func end(_ how: OutputConfirmation.Ending) {
        guard !confirmation.ended else { return }
        tick?.cancel()
        let sending = confirmation.end(how)
        panel.close()
        onEnd(how, sending, confirmation.note(kept: how == .keep))
    }
}

/// A titled panel above the outputs that takes Escape as Revert.
private final class KeyPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

extension OutputConfirmation {
    /// The output an applied edit put on a screen, and that screen's device: an
    /// output's `device` set, or an output made with one (Spec 10 §11).
    static func placed(in applied: [AppliedEdit]) -> (output: Int, device: String)? {
        for edit in applied.reversed() {
            let command = edit.command
            guard command["object"]?.stringValue == "output", let number = command["output"]?.intValue else { continue }
            if command["path"]?.stringValue == "device", let device = command["value"]?.stringValue, !device.isEmpty { return (number, device) }
            if command["cmd"]?.stringValue == "edit.create", let device = command["value"]?["device"]?.stringValue { return (number, device) }
        }
        return nil
    }
}
