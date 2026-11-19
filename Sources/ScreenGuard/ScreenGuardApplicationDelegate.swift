import AppKit

final class ScreenGuardApplicationDelegate: NSObject, NSApplicationDelegate {
    private var terminationPending = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UsageStore.shared.finish()
        AppUsageStore.shared.finish()
        RemoteControlRuntime.shared.stop()
        ActivityLogStore.shared.record(.appExited, source: .app)
        guard OutboundNotification.available else { return .terminateNow }
        guard !terminationPending else { return .terminateLater }
        terminationPending = true

        OutboundNotification.send(.exit) { [weak self] error in
            guard let self, self.terminationPending else { return }
            self.terminationPending = false
            if let error { NSLog("ScreenGuard exit notification failed: %@", error) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.terminationPending else { return }
            self.terminationPending = false
            NSLog("ScreenGuard exit notification timed out")
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
