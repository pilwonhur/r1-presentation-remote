import ApplicationServices
import CoreGraphics
import Foundation
import R1Protocol

/// Acts like a hardware presentation clicker (PRD §4.3, decided 2026-11-27): next presses the
/// Right arrow key and previous presses the Left arrow key, delivered to whichever app is in
/// front — PowerPoint, Keynote, a PDF viewer, a browser. It does not look at any app.
///
/// macOS only lets an app post key presses after the user allows it under
/// System Settings → Privacy & Security → Accessibility. Without that, posted events are
/// silently dropped, so the permission is checked before every key press.
public final class KeyboardController: SlideController {
    /// macOS virtual key codes (Carbon `kVK_RightArrow`, `kVK_LeftArrow`).
    public static let rightArrow: CGKeyCode = 124
    public static let leftArrow: CGKeyCode = 123

    public static func keyCode(for action: SlideAction) -> CGKeyCode {
        action == .next ? rightArrow : leftArrow
    }

    /// Replaceable in tests.
    public var isAllowed: () -> Bool = { AXIsProcessTrusted() }
    public var post: (CGKeyCode) -> Bool = KeyboardController.postKeyPress

    public init() {}

    public func perform(_ action: SlideAction) -> SlideOutcome {
        guard isAllowed() else { return .rejected(Reason.permission) }
        return post(Self.keyCode(for: action)) ? .executed : .rejected(Reason.error)
    }

    public func showStatus() -> ShowStatus {
        isAllowed() ? .ready : .permission
    }

    /// Shows macOS's own prompt that leads to the Accessibility settings. Call only from a
    /// click in the menu, never while presenting (MAC-8).
    public static func requestPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// One key press: key down then key up, posted at the HID level like a real keyboard.
    public static func postKeyPress(_ code: CGKeyCode) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        else { return false }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
