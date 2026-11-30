import AppKit
import DictationCore
import DictationMac

@MainActor enum SingleInstance {
    static let revealNotification = Notification.Name(AppIdentity.bundleIdentifier + ".reveal")
    static let user = "uid-\(getuid())"

    static func acquire() throws -> InstanceLock? {
        try InstanceLock.acquire(at: AppPaths.applicationSupport().appendingPathComponent("instance.lock"))
    }
    static func revealExisting() {
        DistributedNotificationCenter.default().postNotificationName(revealNotification, object: user, userInfo: nil, deliverImmediately: true)
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleIdentifier)
            where app.processIdentifier != getpid() && !app.isTerminated {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }
}
