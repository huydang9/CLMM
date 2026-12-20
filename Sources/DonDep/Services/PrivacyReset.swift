import Foundation

/// Resets what macOS lets one app do (camera, microphone, screen recording, files and folders, automation…) with
/// `/usr/bin/tccutil reset All <bundle ID>`: run directly with an argument array, never through a shell, with a timeout.
/// It changes only your own permissions, so it needs no administrator password; macOS asks the app again next time.
/// tccutil looks the bundle ID up with Launch Services, so it works while macOS still knows a copy of the app.
enum PrivacyReset {
    static let tccutil = "/usr/bin/tccutil"

    /// Runs a tool and returns its standard output when it exits with 0; tests record the call instead.
    typealias Runner = @Sendable (_ executable: String, _ arguments: [String]) -> String?

    static let runner: Runner = { CommandRunner.run($0, $1, timeout: 10) }

    /// Reverse DNS of ASCII letters, digits and hyphens with at least two parts, each starting with a letter or digit (so
    /// it can never be read as an option), at most 255 bytes, and neither Apple's nor CLMM's.
    static func canReset(_ bundleID: String?) -> Bool {
        guard let bundleID, bundleID.utf8.count <= 255,
              bundleID.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+/) != nil else { return false }
        let own = (RemovedAppFinder.ownIDs + [Bundle.main.bundleIdentifier].compactMap { $0 }).map { $0.lowercased() }
        let folded = bundleID.lowercased()
        let apple = LeftoverFinder.isAppleName(folded)
            || RemovedAppFinder.appleLegacyPrefixes.contains { folded == $0 || folded.hasPrefix($0 + ".") }
        return !apple && !own.contains(folded)
    }

    /// True when tccutil confirmed the reset: it exited with 0 and printed nothing, or "Successfully reset All approval
    /// status for <bundle ID>".
    static func reset(_ bundleID: String, run: Runner = runner) -> Bool {
        guard canReset(bundleID), let output = run(tccutil, ["reset", "All", bundleID]) else { return false }
        return isConfirmation(output, for: bundleID)
    }

    static func isConfirmation(_ output: String, for bundleID: String) -> Bool {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        // Some versions spell it "Succesfully".
        return text.wholeMatch(of: /Success?fully reset All approval status for (.+)/)?.1 == Substring(bundleID)
    }
}
