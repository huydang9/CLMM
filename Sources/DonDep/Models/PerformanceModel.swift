import AppKit
import Observation

@MainActor @Observable
final class PerformanceModel {
    private(set) var apps: [AppUsage] = []

    /// Refreshes the app list every few seconds while the caller's task is alive.
    func monitor() async {
        while !Task.isCancelled {
            apps = await ProcessStats.appsByMemory()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Asks the app itself to quit, never a helper: helpers end with their app.
    func quit(_ app: AppUsage) {
        NSRunningApplication(processIdentifier: app.id)?.terminate()
        apps.removeAll { $0.id == app.id }
    }
}
