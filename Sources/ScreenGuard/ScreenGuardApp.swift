import SwiftUI
import Darwin

@main
struct ScreenGuardApp: App {
    @NSApplicationDelegateAdaptor(ScreenGuardApplicationDelegate.self) private var applicationDelegate
    @StateObject private var model: ScreenGuardModel
    @StateObject private var usage: UsageStore
    @StateObject private var activity: ActivityLogStore

    init() {
        switch AppInstanceLock.shared.acquire() {
        case .acquired: break
        case .alreadyRunning:
            NSRunningApplication.runningApplications(withBundleIdentifier: "local.skyoo.ScreenGuard")
                .first { $0.processIdentifier != getpid() }?.activate(options: [.activateIgnoringOtherApps])
            exit(EXIT_SUCCESS)
        case .unavailable:
            fputs("ScreenGuard cannot acquire its private instance lock.\n", stderr)
            exit(78)
        }
        _model = StateObject(wrappedValue: ScreenGuardModel())
        _usage = StateObject(wrappedValue: UsageStore.shared)
        _activity = StateObject(wrappedValue: ActivityLogStore.shared)
    }

    var body: some Scene {
        MenuBarExtra {
            ScreenGuardMenu(model: model, usage: usage, activity: activity)
        } label: {
            Image(systemName: model.statusSymbol)
                .accessibilityLabel("屏幕守护")
        }
        .menuBarExtraStyle(.window)
    }
}
