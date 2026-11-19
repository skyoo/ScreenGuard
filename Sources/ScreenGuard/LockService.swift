import ApplicationServices
import AppKit
import CoreGraphics
import Foundation

enum LockService {
    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    static func lockScreen() throws {
        guard isAccessibilityGranted else {
            throw LockError.accessibilityPermissionRequired
        }

        guard let control = CGEventSource(stateID: .hidSystemState),
              let command = CGEventSource(stateID: .hidSystemState) else {
            throw LockError.eventSourceUnavailable
        }

        // macOS's documented Control-Command-Q shortcut locks the current session.
        // Posting the same key event avoids shelling out to private system binaries.
        let keyCodeQ: CGKeyCode = 12
        let keyDown = CGEvent(keyboardEventSource: control, virtualKey: keyCodeQ, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: command, virtualKey: keyCodeQ, keyDown: false)
        keyDown?.flags = [.maskControl, .maskCommand]
        keyUp?.flags = [.maskControl, .maskCommand]
        guard let keyDown, let keyUp else {
            throw LockError.eventCreationFailed
        }

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    enum LockError: LocalizedError {
        case accessibilityPermissionRequired
        case eventSourceUnavailable
        case eventCreationFailed

        var errorDescription: String? {
            switch self {
            case .accessibilityPermissionRequired:
                return "请授予辅助功能权限"
            case .eventSourceUnavailable:
                return "无法创建系统键盘事件源"
            case .eventCreationFailed:
                return "无法创建锁屏事件"
            }
        }
    }
}
