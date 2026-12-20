import Foundation

/// Claude Code's saved conversations, listed as AI Chat History and never pre-selected: whether to keep them is the
/// user's call, since a session whose files are gone can't be resumed or read again. In each Claude configuration folder
/// (~/.claude, and others such as ~/.claude-work), in each project's folder:
/// - a session's own folder, holding its agents' conversations and the long tool output it saved, once nothing in it
///   changed for `sessionIdleDays`; the conversation itself stays, so the session can still be resumed;
/// - a session's conversation (`<id>.jsonl`) once unchanged for `conversationIdleDays`, the age at which Claude Code's
///   own cleanup (`cleanupPeriodDays`, 30 by default) removes it.
/// A `memory` folder (what Claude remembers between sessions) is never listed, nor anything a running program uses.
struct ChatHistoryScanner: Sendable {
    static let sessionIdleDays = 7
    static let conversationIdleDays = 30
    /// How much of a conversation is read to find its first question.
    static let titleReadLimit = 256 * 1024

    let home: URL
    var exclusions: Exclusions = .saved
    var pathsInUse = PathsInUse()
    var now: Date = .now

    /// ~/.claude and other hidden folders named `.claude-…` that hold a `projects` folder and Claude's settings or history.
    func configurationFolders() -> [URL] {
        FileSize.children(of: home).filter { url in
            let name = url.lastPathComponent
            guard name == ".claude" || name.hasPrefix(".claude-") else { return false }
            let path = CleanupPlan.canonicalPath(url)
            return JunkScanner.isRealFolder(path) && JunkScanner.isRealFolder(path + "/projects")
                && ["settings.json", "history.jsonl"].contains { FileManager.default.fileExists(atPath: path + "/" + $0) }
        }
    }

    func scan() -> [JunkItem] {
        configurationFolders().flatMap { configuration in
            let profile = configuration.lastPathComponent == ".claude" ? nil : configuration.lastPathComponent
            return FileSize.children(of: configuration.appending(path: "projects")).flatMap { project -> [JunkItem] in
                guard JunkScanner.isRealFolder(CleanupPlan.canonicalPath(project)) else { return [] }
                let owner = Self.owner(project: project.lastPathComponent, profile: profile)
                return FileSize.children(of: project).compactMap { item(for: $0, owner: owner) }
            }
        }
    }

    private func item(for url: URL, owner: String) -> JunkItem? {
        let path = CleanupPlan.canonicalPath(url), name = url.lastPathComponent
        guard name != "memory", !name.hasPrefix("."), !exclusions.excludes(url), !pathsInUse.contains(path) else { return nil }
        let isFolder = JunkScanner.isRealFolder(path)
        // A session's folder is named after its conversation; anything else in a project's folder is left alone.
        guard isFolder ? Self.isSessionID(name) : name.hasSuffix(".jsonl") && Self.isSessionID(String(name.dropLast(6))) else {
            return nil
        }
        let measurement = FileSize.measure(url)
        guard measurement.allocated > 0, !measurement.containsGitRepository, let changed = measurement.newestModification else {
            return nil
        }
        let days = Int(now.timeIntervalSince(changed) / 86_400)
        guard days >= (isFolder ? Self.sessionIdleDays : Self.conversationIdleDays) else { return nil }
        let conversation = isFolder ? url.deletingLastPathComponent().appending(path: name + ".jsonl") : url
        let note = exclusions.hasExcludedItems(inside: url) ? JunkScanner.containsIgnoredNote
            : isFolder ? String(localized: "Agent chats and tool output, \(days) days unused. The chat itself stays.")
            : String(localized: "Chat from \(ListDate.string(changed, now: now)). It can't be resumed once removed.")
        return JunkItem(url: url, size: measurement.allocated, selectedByDefault: false, note: note,
                        fingerprint: Fingerprint(url: url), owner: owner, label: Self.firstQuestion(in: conversation))
    }

    /// "Claude Code · Desktop-CLMM": the project folder's name (its path with "/" and "." as "-") without the home folder.
    static func owner(project: String, profile: String?) -> String {
        let user = "-Users-" + NSUserName() + "-"
        let place = project.hasPrefix(user) ? String(project.dropFirst(user.count)) : project
        return ["Claude Code" + (profile.map { " (\($0))" } ?? ""), place.isEmpty ? nil : place].compactMap { $0 }.joined(separator: " · ")
    }

    /// A conversation's ID: a UUID.
    static func isSessionID(_ name: String) -> Bool { UUID(uuidString: name) != nil }

    /// The first thing the user asked in a conversation, on one line and at most 80 characters, to tell sessions apart.
    /// Only the start of the file is read; commands, system notes and tool results are skipped.
    static func firstQuestion(in conversation: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: conversation) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: titleReadLimit) else { return nil }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  entry["type"] as? String == "user", entry["isMeta"] as? Bool != true,
                  let message = entry["message"] as? [String: Any] else { continue }
            let text: String? = switch message["content"] {
            case let string as String: string
            case let parts as [[String: Any]]: parts.first { $0["type"] as? String == "text" }?["text"] as? String
            default: nil
            }
            let line = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !line.isEmpty, !line.hasPrefix("<") else { continue }
            return line.count > 80 ? String(line.prefix(79)) + "…" : line
        }
        return nil
    }
}
