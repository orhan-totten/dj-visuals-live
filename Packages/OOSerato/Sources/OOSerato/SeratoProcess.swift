import AppKit

public enum SeratoProcess {
    public static let simulatorBundleID = "com.onone.visuals.oosim"

    /// Query on demand so a restart cannot leave a stale PID cached in the bridge.
    @MainActor
    public static func runningPID(includeSimulator: Bool = false) -> Int32? {
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        if let serato = apps.first(where: {
            matches(bundleID: $0.bundleIdentifier, processName: $0.executableURL?.lastPathComponent)
                || matches(bundleID: $0.bundleIdentifier, processName: $0.localizedName)
        }) {
            return serato.processIdentifier
        }
        if includeSimulator {
            return apps.first { $0.bundleIdentifier == simulatorBundleID }?.processIdentifier
        }
        return nil
    }

    public static func matches(bundleID: String?, processName: String?) -> Bool {
        bundleID?.hasPrefix("com.serato.") == true && processName == "Serato DJ Pro"
    }
}
