import Foundation

/// What an app leaves outside the bundle-ID folders of ~/Library: the crash, hang and diagnostic reports macOS names after
/// its process in ~/Library/Logs/DiagnosticReports, and the items named exactly after its bundle ID in your own temporary
/// and cache folders (/private/var/folders/…/T and …/C). Both are matched exactly, never by part of a name.
enum AppTraces {
    /// Relative to ~/Library.
    static let reportsFolder = "Logs/DiagnosticReports"
    static let reportExtensions: Set<String> = ["ips", "crash", "spin", "hang", "diag"]

    /// Your temporary and cache folders (`confstr`), where an app's items are named after its bundle ID.
    static var darwinFolders: [URL] { [FileFacts.userTemporaryFolder, FileFacts.userCacheFolder].compactMap { $0 } }

    /// A report of exactly this process: its name, case-sensitive, then `-` or `_` and the date it was written
    /// (`Editor-2026-10-01-123456.ips`, `Editor_2026-10-01-123456_Mac.crash`, `….cpu_resource.diag`). "Editor Helper" and
    /// "EditorPro" are other processes.
    static func isReport(_ fileName: String, of process: String) -> Bool {
        guard !process.isEmpty, !process.contains("/"), fileName.hasPrefix(process) else { return false }
        return isReportTail(fileName.dropFirst(process.count))
    }

    /// The shape of any report, whatever its process: all that removal allows in DiagnosticReports.
    static func isReportName(_ fileName: String) -> Bool {
        fileName.indices.contains { index in
            index > fileName.startIndex && ["-", "_"].contains(fileName[index]) && isReportTail(fileName[index...])
        }
    }

    /// `-` or `_`, the date and time (`2026-10-01-123456`), anything without a slash, and a report's extension.
    private static func isReportTail(_ tail: Substring) -> Bool {
        guard let separator = tail.first, separator == "-" || separator == "_", !tail.contains("/"),
              tail.dropFirst().prefixMatch(of: /\d{4}-\d{2}-\d{2}-\d{6}/) != nil,
              let dot = tail.lastIndex(of: ".") else { return false }
        return reportExtensions.contains(String(tail[tail.index(after: dot)...]))
    }

    /// A name in your temporary or cache folder that may be an app's own: shaped like a bundle ID (reverse DNS, 3 parts
    /// or more) and not Apple's. Shorter or looser names (`clang`, `Electron`) could be anyone's.
    static func isAppItemName(_ name: String) -> Bool {
        RemovedAppFinder.isBundleIDShaped(name) && !LeftoverFinder.isAppleName(name)
    }
}
