import CoreGraphics
import Foundation
import IOKit

enum DisplayState {
    case awake
    case asleep
    case partiallyAsleep
    case unknown

    var description: String {
        switch self {
        case .awake: return "亮屏"
        case .asleep: return "已熄屏"
        case .partiallyAsleep: return "部分熄屏"
        case .unknown: return "未知"
        }
    }
}

enum LockState {
    case locked
    case unlocked
    case unknown

    var description: String {
        switch self {
        case .locked: return "已锁屏"
        case .unlocked: return "未锁屏"
        case .unknown: return "未知"
        }
    }
}

struct SystemState {
    let display: DisplayState
    let lock: LockState

    var displayDescription: String { display.description }
    var lockDescription: String { lock.description }
}

enum SystemStateReader {
    static func read() -> SystemState {
        SystemState(
            display: displayState(),
            lock: lockState()
        )
    }

    private static func displayState() -> DisplayState {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return .unknown
        }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var actualCount: UInt32 = 0
        guard CGGetOnlineDisplayList(count, &displays, &actualCount) == .success,
              actualCount > 0 else {
            return .unknown
        }

        var sleepingCount = 0
        for display in displays.prefix(Int(actualCount)) {
            let asleep = CGDisplayIsAsleep(display)
            guard asleep == 0 || asleep == 1 else { return .unknown }
            if asleep == 1 { sleepingCount += 1 }
        }

        if sleepingCount == 0 { return .awake }
        if sleepingCount == actualCount { return .asleep }
        return .partiallyAsleep
    }

    private static func lockState() -> LockState {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != 0 else { return .unknown }
        defer { IOObjectRelease(root) }

        guard let locked = IORegistryEntryCreateCFProperty(
            root, "IOConsoleLocked" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? Bool else {
            return .unknown
        }
        return locked ? .locked : .unlocked
    }
}
