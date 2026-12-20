import Foundation

enum Cleaner {
    struct Request: Sendable {
        let url: URL
        /// The fingerprint captured when the item was reviewed; removal is refused if it no longer matches.
        let reviewed: Fingerprint?
        /// Size shown for the item, kept in the activity log.
        var size: Int64 = 0
    }

    struct Failure: Sendable {
        let url: URL
        let message: String
        /// The user cancelled macOS's password prompt.
        var isCancelled = false
    }

    struct Outcome: Sendable {
        var removed: [URL] = []
        var failures: [Failure] = []
        /// What was recorded for each removed item (also written to the session's log, when there is one).
        var entries: [ActivityLog.Entry] = []

        mutating func merge(_ other: Outcome) {
            removed += other.removed
            failures += other.failures
            entries += other.entries
        }
    }

    /// Moves `url` to the Trash and returns where it landed.
    @Sendable static func systemTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    /// Re-checks each item with `policy`, then moves it to the Trash, or deletes it when `permanently` is set
    /// (only allowed for items already in the Trash). Each removal is confirmed and recorded in `session`'s log.
    /// An app DonDep may not move (installed by an administrator or the App Store, or protected by App Management) is
    /// handed to `finderTrash`, which asks for an administrator password the way Finder does.
    static func remove(_ requests: [Request], scope: RemovalPolicy.Scope, permanently: Bool,
                       policy: RemovalPolicy = RemovalPolicy(), session: ActivitySession? = nil,
                       moveToTrash: @Sendable (URL) throws -> URL? = systemTrash,
                       finderTrash: @Sendable (URL) throws -> URL? = FinderTrash.trash,
                       onProgress: (@Sendable (URL) -> Void)? = nil) -> Outcome {
        var outcome = Outcome()
        for request in requests {
            defer { onProgress?(request.url) }
            if let refusal = policy.check(request.url, scope: scope, reviewed: request.reviewed, permanently: permanently) {
                outcome.failures.append(Failure(url: request.url, message: refusal.description))
                continue
            }
            let path = request.url.path(percentEncoded: false).trimmingSuffix("/")
            let before = Fingerprint(path: path)
            do {
                var trashed: URL?
                if permanently {
                    try FileManager.default.removeItem(at: request.url)
                } else {
                    do {
                        trashed = try moveToTrash(request.url)
                    } catch where scope == .application && FinderTrash.isPermissionError(error) {
                        trashed = try finderTrash(request.url)
                    }
                }
                // The original path must no longer hold the item.
                if let before, let now = Fingerprint(path: path), now.device == before.device, now.inode == before.inode {
                    outcome.failures.append(Failure(url: request.url, message: String(localized: "It is still in its folder.")))
                    continue
                }
                outcome.removed.append(request.url)
                outcome.entries.append(entry(for: request, path: path, before: before, trashed: trashed,
                                             permanently: permanently, scope: scope, session: session))
            } catch let failure as FinderTrash.Failure {
                outcome.failures.append(Failure(url: request.url, message: failure.description, isCancelled: failure == .cancelled))
            } catch {
                outcome.failures.append(Failure(url: request.url, message: message(for: error, at: path, scope: scope)))
            }
        }
        session?.log.append(outcome.entries)
        return outcome
    }

    /// An app's files in /Library, which DonDep may never move itself: each item is checked with `policy` as reviewed in
    /// `plan`, then all that pass go to Finder in one request (`FinderTrash.trashAll`), so macOS asks for the
    /// administrator password once. Each is then confirmed gone and recorded, like any removal. Trash only.
    static func removeThroughFinder(_ selection: [URL], reviewedIn plan: CleanupPlan, now: Date = .now, sizes: [URL: Int64] = [:],
                                    policy: RemovalPolicy = RemovalPolicy(), session: ActivitySession? = nil,
                                    finderTrash: @Sendable ([URL]) throws -> [URL?] = FinderTrash.trashAll) -> Outcome {
        if let refusal = plan.refusal(for: selection, at: now) {
            return Outcome(failures: selection.map { Failure(url: $0, message: refusal.description) })
        }
        var policy = policy
        policy.allowedItems.formUnion(plan.allowedItems)
        var outcome = Outcome()
        var accepted: [(request: Request, path: String, before: Fingerprint?)] = []
        for request in plan.requests(for: selection) {
            if let refusal = policy.check(request.url, scope: plan.scope, reviewed: request.reviewed) {
                outcome.failures.append(Failure(url: request.url, message: refusal.description))
                continue
            }
            var sized = request
            if let size = sizes[request.url] { sized.size = size }
            let path = request.url.path(percentEncoded: false).trimmingSuffix("/")
            accepted.append((sized, path, Fingerprint(path: path)))
        }
        guard !accepted.isEmpty else { return outcome }

        let trashed: [URL?]
        do {
            trashed = try finderTrash(accepted.map(\.request.url))
        } catch let failure as FinderTrash.Failure {
            let message = failure == .cancelled ? String(localized: "The password prompt was cancelled.") : failure.description
            outcome.failures += accepted.map { Failure(url: $0.request.url, message: message, isCancelled: failure == .cancelled) }
            return outcome
        } catch {
            outcome.failures += accepted.map { Failure(url: $0.request.url, message: error.localizedDescription) }
            return outcome
        }
        for (index, item) in accepted.enumerated() {
            // The original path must no longer hold the item.
            if let before = item.before, let now = Fingerprint(path: item.path), now.device == before.device, now.inode == before.inode {
                outcome.failures.append(Failure(url: item.request.url, message: String(localized: "It is still in its folder.")))
                continue
            }
            outcome.removed.append(item.request.url)
            outcome.entries.append(entry(for: item.request, path: item.path, before: item.before,
                                         trashed: trashed.indices.contains(index) ? trashed[index] : nil,
                                         permanently: false, scope: plan.scope, session: session))
        }
        session?.log.append(outcome.entries)
        return outcome
    }

    /// macOS (Sonoma and later) asks before letting DonDep change another app's container; a refusal gets a message
    /// saying how to allow it instead of the bare permission error.
    static func message(for error: Error, at path: String, scope: RemovalPolicy.Scope) -> String {
        let inContainer = ["/Library/Containers/", "/Library/Group Containers/"].contains { path.contains($0) }
        if scope == .appLeftover || scope == .junk, inContainer, FinderTrash.isPermissionError(error) {
            return String(localized: "macOS didn't let CLMM change this app's data. Allow it when macOS asks, or give CLMM Full Disk Access in System Settings › Privacy & Security.")
        }
        return error.localizedDescription
    }

    /// The Trash copy is recorded only when `lstat` finds the same object there; otherwise Put Back is not offered.
    private static func entry(for request: Request, path: String, before: Fingerprint?, trashed: URL?, permanently: Bool,
                              scope: RemovalPolicy.Scope, session: ActivitySession?) -> ActivityLog.Entry {
        let trashPath = trashed.map { $0.path(percentEncoded: false).trimmingSuffix("/") }
        var identity: ActivityLog.Identity?
        if let trashPath, let before, let landed = Fingerprint(path: trashPath),
           landed.device == before.device, landed.inode == before.inode {
            identity = ActivityLog.Identity(landed)
        }
        let size = request.size > 0 ? request.size : (before?.isRegularFile == true ? before?.size ?? 0 : 0)
        return ActivityLog.Entry(session: session?.id ?? UUID(), module: session?.module ?? "", scope: String(describing: scope),
                                 originalPath: path, trashPath: trashPath, deletedPermanently: permanently,
                                 size: size, date: .now, identity: identity)
    }

    /// `verb` is already localized, e.g. `String(localized: "Cleaned")`. Skipped items are counted by reason
    /// (see `skipSummary`); the Details list shows each one.
    static func summary(of outcome: Outcome, freed: Int64, verb: String) -> String {
        let items = String(localized: "\(outcome.removed.count) items")
        var message = "\(verb) \(items) (\(ByteFormat.string(freed)))."
        if let skipped = skipSummary(outcome.failures) {
            message += " " + skipped
        }
        return message
    }
}

/// Moves an app to the Trash through Finder, for apps DonDep may not move itself: Finder shows macOS's own
/// administrator password prompt and is let past App Management. Runs `/usr/bin/osascript` (safe off the main
/// thread, unlike `NSAppleScript`) with the path as an argument, never as part of the script.
enum FinderTrash {
    struct Result: Sendable {
        var status: Int32
        var output: String
        var error: String
    }

    /// Runs osascript with these arguments; tests replace it so Finder is never asked.
    typealias Runner = @Sendable (_ arguments: [String]) throws -> Result

    enum Failure: Error, Equatable, CustomStringConvertible {
        /// The user cancelled the password prompt (-128).
        case cancelled
        /// DonDep may not control Finder (-1743, or -1744 when macOS could not ask).
        case notAllowed
        case failed(String)

        var description: String {
            switch self {
            case .cancelled: String(localized: "Uninstall cancelled.")
            case .notAllowed: String(localized: "Allow CLMM to control Finder in System Settings › Privacy & Security › Automation, then try again.")
            case .failed(let message): message
            }
        }
    }

    /// Prints the item's path in the Trash, so it can be put back. The timeout leaves time to type the password.
    /// Variable names must not be Finder terms: inside `tell application "Finder"`, `target` or `item` would mean
    /// Finder's own properties ("Can't get target", -1728). If the Trash path can't be read back, it prints nothing
    /// and the move still counts; only Put Back is lost.
    static let script = [
        "on run argv",
        "set appBundle to POSIX file (item 1 of argv) as alias",
        "with timeout of 600 seconds",
        "tell application \"Finder\" to set trashedBundle to delete appBundle",
        "end timeout",
        "try",
        "return POSIX path of (trashedBundle as alias)",
        "on error",
        "return \"\"",
        "end try",
        "end run",
    ]

    /// Moves several items in one Finder request, so macOS asks for the password once, and prints each one's path in the
    /// Trash on a line of its own, in order. The same rules as `script`: paths as arguments, no Finder terms as names.
    static let listScript = [
        "on run argv",
        "set doomed to {}",
        "repeat with onePath in argv",
        "set end of doomed to (POSIX file (onePath as text) as alias)",
        "end repeat",
        "with timeout of 600 seconds",
        "tell application \"Finder\" to set trashedItems to delete doomed",
        "end timeout",
        "set printed to \"\"",
        "try",
        "if class of trashedItems is not list then set trashedItems to {trashedItems}",
        "repeat with trashedOne in trashedItems",
        "set printed to printed & (POSIX path of (trashedOne as alias)) & linefeed",
        "end repeat",
        "on error",
        "return \"\"",
        "end try",
        "return printed",
        "end run",
    ]

    @Sendable static func trash(_ url: URL) throws -> URL? { try trash(url, run: osascript) }

    @Sendable static func trashAll(_ urls: [URL]) throws -> [URL?] { try trashAll(urls, run: osascript) }

    /// Where each item landed in the Trash, in order; nil where Finder's answer can't be read (only Put Back is lost).
    static func trashAll(_ urls: [URL], run: Runner) throws -> [URL?] {
        guard !urls.isEmpty else { return [] }
        let result = try run(listScript.flatMap { ["-e", $0] } + urls.map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        guard result.status == 0 else { throw failure(from: result.error) }
        let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false)
        return urls.indices.map { index in
            guard lines.indices.contains(index) else { return nil }
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("/") ? URL(filePath: line) : nil
        }
    }

    static func trash(_ url: URL, run: Runner) throws -> URL? {
        let path = url.path(percentEncoded: false).trimmingSuffix("/")
        let result = try run(script.flatMap { ["-e", $0] } + [path])
        guard result.status == 0 else { throw failure(from: result.error) }
        let trashed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trashed.hasPrefix("/") ? URL(filePath: trashed) : nil
    }

    /// osascript ends an error with its AppleScript number, e.g. "0:12: execution error: User canceled. (-128)".
    static func failure(from error: String) -> Failure {
        let text = error.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text.firstMatch(of: /\((-?\d+)\)$/).flatMap({ Int($0.1) }) {
        case -128: return .cancelled
        case -1743, -1744: return .notAllowed
        default:
            let message = text.replacing(/^\d+:\d+:\s/, with: "").replacing(/^execution error:\s/, with: "")
            return .failed(message.isEmpty ? String(localized: "Finder could not move it to the Trash.") : message)
        }
    }

    /// DonDep may not move it: no write permission (`NSFileWriteNoPermissionError`), `EACCES` or `EPERM`, also when
    /// wrapped as an underlying error.
    static func isPermissionError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteNoPermissionError { return true }
            if error.domain == NSPOSIXErrorDomain, error.code == Int(EACCES) || error.code == Int(EPERM) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    @Sendable static func osascript(_ arguments: [String]) throws -> Result {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = arguments
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let reported = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: printed, as: UTF8.self),
                      error: String(decoding: reported, as: UTF8.self))
    }
}
