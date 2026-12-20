import AppKit
import Darwin
import Foundation
import Observation

/// Whether DonDep has Full Disk Access. Without it macOS hides some caches and app files, so a scan finds less than
/// is there. Checked by listing a folder macOS protects (never reading a file in it), and again whenever DonDep
/// becomes active, so turning it on in System Settings shows up straight away.
@MainActor @Observable
final class FullDiskAccess {
    enum Status: Equatable, Sendable {
        case granted
        case notGranted
        /// None of the protected folders exist, so there is nothing to tell.
        case unknown
    }

    static let shared = FullDiskAccess()

    /// The Full Disk Access list in System Settings › Privacy & Security.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    private(set) var status: Status = .unknown
    /// "Not now" hides the banners until DonDep quits.
    var isDismissed = false

    /// Banners show only when access is known to be missing and the user hasn't put them off.
    var showsBanner: Bool { status == .notGranted && !isDismissed }

    @ObservationIgnored private let probeFolders: [String]
    @ObservationIgnored private var observer: NSObjectProtocol?

    init(home: URL = FileFacts.userHome, observesActivation: Bool = true) {
        probeFolders = Self.probeFolders(home: home)
        refresh()
        guard observesActivation else { return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        #if DEBUG
        if let forced = Self.previewStatus {
            status = forced
            return
        }
        #endif
        let found = Self.probe(probeFolders)
        if found != status { status = found }
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }

    /// Folders only Full Disk Access can list, tried in order: Safari's, Mail's, then the one holding the privacy
    /// database (TCC.db).
    nonisolated static func probeFolders(home: URL) -> [String] {
        let library = home.appending(path: "Library").path(percentEncoded: false)
        return ["Safari", "Mail", "Application Support/com.apple.TCC"].map { library + "/" + $0 }
    }

    /// Opens each folder for listing until one answers: refused (EPERM or EACCES) means no access, listed means access.
    /// A folder that doesn't exist is skipped. Only names are listed, and only the first; no file is opened.
    nonisolated static func probe(_ folders: [String]) -> Status {
        for folder in folders {
            switch canList(folder) {
            case true?: return .granted
            case false?: return .notGranted
            case nil: continue
            }
        }
        return .unknown
    }

    /// True if listed, false if refused, nil if it is missing or not a folder.
    nonisolated static func canList(_ path: String) -> Bool? {
        guard let directory = opendir(path) else {
            return errno == EPERM || errno == EACCES ? false : nil
        }
        defer { closedir(directory) }
        errno = 0
        // macOS may allow opening the folder and refuse reading its entries.
        if readdir(directory) == nil, errno == EPERM || errno == EACCES { return false }
        return true
    }

    #if DEBUG
    /// Preview launches only: `--full-disk-access missing` (or `granted`) shows that state whatever the real one is.
    private static let previewStatus: Status? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--full-disk-access"), arguments.indices.contains(index + 1) else { return nil }
        switch arguments[index + 1] {
        case "missing", "denied", "notGranted": return .notGranted
        case "granted": return .granted
        default: return nil
        }
    }()
    #endif
}
