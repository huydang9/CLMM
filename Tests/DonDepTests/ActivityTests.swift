import Foundation
import Testing
@testable import DonDep

/// Stands in for the system Trash: moves items into `.Trash` inside the temporary folder, never the real Trash.
private func fakeTrash(in home: TemporaryDirectory) throws -> @Sendable (URL) throws -> URL? {
    let trash = home.path(".Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    return { url in
        let destination = trash.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

private func sampleEntry(_ name: String, session: UUID = UUID(), date: Date = .now) -> ActivityLog.Entry {
    ActivityLog.Entry(session: session, module: Module.cleanup.rawValue, scope: "junk", originalPath: "/nowhere/\(name)",
                      trashPath: "/nowhere/.Trash/\(name)", deletedPermanently: false, size: 1_000, date: date,
                      identity: ActivityLog.Identity(device: 1, inode: 2, isDirectory: false, isRegularFile: true, size: 1_000, modifiedNanos: 3))
}

struct ActivityLogTests {
    @Test func persistsAcrossInstancesAndCapsHistory() throws {
        let folder = try TemporaryDirectory()
        let session = UUID()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
        let entries = (0 ..< 4).map { sampleEntry("item\($0)", session: session, date: start.addingTimeInterval(Double($0))) }
        ActivityLog(directory: folder.url, limit: 3).append(entries)

        let reopened = ActivityLog(directory: folder.url, limit: 3)
        // Newest first, the oldest dropped by the cap, every field intact.
        #expect(reopened.entries() == Array(entries.suffix(3).reversed()))

        reopened.markRestored([entries[3].id], at: start)
        let again = ActivityLog(directory: folder.url).entries()
        #expect(again.first?.restoredAt == start)
        #expect(again.first?.canPutBack == false && again.last?.canPutBack == true)
    }

    @Test func toleratesACorruptFile() throws {
        let folder = try TemporaryDirectory()
        let file = folder.path("Activity.json")
        try Data("{ not json".utf8).write(to: file)

        let log = ActivityLog(directory: folder.url)
        #expect(log.entries().isEmpty)
        let entry = sampleEntry("fresh")
        log.append([entry])

        #expect(ActivityLog(directory: folder.url).entries() == [entry])
        #expect(FileManager.default.fileExists(atPath: folder.path("Activity.corrupt.json").path))
    }
}

struct PutBackTests {
    /// Moves `relative` to the fake Trash through `Cleaner`, recording it in a log inside the temporary folder.
    private func trash(_ relative: String, in home: TemporaryDirectory, log: ActivityLog) throws -> ActivityLog.Entry {
        let session = ActivitySession(module: .largeFiles, log: log)
        let outcome = Cleaner.remove([Cleaner.Request(url: home.path(relative), reviewed: nil, size: 4_096)], scope: .userFile,
                                     permanently: false, policy: RemovalPolicy(home: home.url), session: session,
                                     moveToTrash: try fakeTrash(in: home))
        #expect(outcome.failures.isEmpty)
        return try #require(outcome.entries.first)
    }

    @Test func cleanerRecordsTheTrashCopyAndPutBackRestoresIt() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        let original = try home.write(bytes: 4_096, to: "Movies/clip.mov")
        let folder = home.path("Documents/Old Project")
        try home.write(bytes: 100, to: "Documents/Old Project/notes.txt")

        let entry = try trash("Movies/clip.mov", in: home, log: log)
        let folderEntry = try trash("Documents/Old Project", in: home, log: log)

        #expect(entry.originalPath == original.path(percentEncoded: false))
        #expect(entry.trashPath == home.path(".Trash/clip.mov").path(percentEncoded: false))
        #expect(entry.identity != nil && entry.size == 4_096 && entry.module == "largeFiles" && entry.scope == "userFile")
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(log.entries().count == 2)

        let result = PutBack.restore(log.entries(), log: log)

        #expect(Set(result.restored) == [entry.id, folderEntry.id] && result.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "notes.txt").path))
        #expect(!FileManager.default.fileExists(atPath: home.path(".Trash/clip.mov").path))
        let reread = ActivityLog(directory: home.path("Support")).entries()
        #expect(reread.allSatisfy { $0.isRestored })
        #expect(PutBack.check(log.entries()[0]) == .alreadyRestored)
    }

    @Test func refusesWhenTheOriginalPathIsOccupied() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        try home.write(bytes: 4_096, to: "Movies/clip.mov")
        let entry = try trash("Movies/clip.mov", in: home, log: log)
        try home.write(bytes: 10, to: "Movies/clip.mov")

        #expect(PutBack.check(entry) == .originalOccupied)
        let result = PutBack.restore([entry], log: log)
        #expect(result.restored.isEmpty && result.failures.first?.refusal == .originalOccupied)
        // Neither the new file nor the Trash copy was touched.
        #expect(try Data(contentsOf: home.path("Movies/clip.mov")).count == 10)
        #expect(FileManager.default.fileExists(atPath: home.path(".Trash/clip.mov").path))
        #expect(log.entries().first?.isRestored == false)
    }

    @Test func refusesWhenTheTrashCopyChanged() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        try home.write(bytes: 4_096, to: "Movies/clip.mov")
        try home.write(bytes: 4_096, to: "Movies/other.mov")
        let edited = try trash("Movies/clip.mov", in: home, log: log)
        let replaced = try trash("Movies/other.mov", in: home, log: log)

        try Data(repeating: 1, count: 10).write(to: home.path(".Trash/clip.mov"))
        try FileManager.default.removeItem(at: home.path(".Trash/other.mov"))
        try home.write(bytes: 4_096, to: ".Trash/other.mov")

        #expect(PutBack.check(edited) == .trashCopyChanged)
        #expect(PutBack.check(replaced) == .trashCopyChanged)
        try FileManager.default.removeItem(at: home.path(".Trash/other.mov"))
        #expect(PutBack.check(replaced) == .trashCopyMissing)
        #expect(!FileManager.default.fileExists(atPath: home.path("Movies/clip.mov").path))
    }

    @Test func refusesMissingOrSymlinkedParentsAndPermanentDeletes() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        try home.write(bytes: 4_096, to: "Projects/A/build.log")
        try home.write(bytes: 4_096, to: "Projects/B/build.log")
        let missing = try trash("Projects/A/build.log", in: home, log: log)
        try FileManager.default.removeItem(at: home.path("Projects/A"))
        #expect(PutBack.check(missing) == .parentMissing)

        // ~/Projects/B replaced by a link to elsewhere: putting back through it is refused.
        try FileManager.default.moveItem(at: home.path(".Trash/build.log"), to: home.path(".Trash/a.log"))
        let linked = try trash("Projects/B/build.log", in: home, log: log)
        try FileManager.default.removeItem(at: home.path("Projects/B"))
        try FileManager.default.createDirectory(at: home.path("Elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.path("Projects/B"), withDestinationURL: home.path("Elsewhere"))
        #expect(PutBack.check(linked) == .notCanonical)

        try home.write(bytes: 100, to: ".Trash/old.zip")
        let outcome = Cleaner.remove([Cleaner.Request(url: home.path(".Trash/old.zip"), reviewed: nil)], scope: .junk, permanently: true,
                                     policy: RemovalPolicy(home: home.url), session: ActivitySession(module: .cleanup, log: log))
        let deleted = try #require(outcome.entries.first)
        #expect(deleted.deletedPermanently && deleted.trashPath == nil && !deleted.canPutBack)
        #expect(PutBack.check(deleted) == .deletedPermanently)
    }

    @Test func cleanerFailsWhenTheItemDidNotMove() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        let file = try home.write(bytes: 4_096, to: "Movies/clip.mov")
        let outcome = Cleaner.remove([Cleaner.Request(url: file, reviewed: nil)], scope: .userFile, permanently: false,
                                     policy: RemovalPolicy(home: home.url), session: ActivitySession(module: .largeFiles, log: log),
                                     moveToTrash: { $0 })
        #expect(outcome.removed.isEmpty && outcome.failures.count == 1)
        #expect(log.entries().isEmpty)
    }
}

@MainActor
struct ActivityModelTests {
    @Test func groupsSessionsAndPutsOneBack() async throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        let trash = try fakeTrash(in: home)
        let policy = RemovalPolicy(home: home.url)
        try home.write(bytes: 4_096, to: "Movies/a.mov")
        try home.write(bytes: 4_096, to: "Movies/b.mov")
        try home.write(bytes: 4_096, to: "Movies/c.mov")
        let first = ActivitySession(module: .largeFiles, log: log)
        let second = ActivitySession(module: .spaceMap, log: log)
        _ = Cleaner.remove(["a.mov", "b.mov"].map { Cleaner.Request(url: home.path("Movies/\($0)"), reviewed: nil, size: 100) },
                           scope: .userFile, permanently: false, policy: policy, session: first, moveToTrash: trash)
        _ = Cleaner.remove([Cleaner.Request(url: home.path("Movies/c.mov"), reviewed: nil, size: 50)],
                           scope: .userFile, permanently: false, policy: policy, session: second, moveToTrash: trash)

        let model = ActivityModel(log: log)
        await model.load()
        #expect(model.sessions.map(\.id) == [second.id, first.id])
        #expect(model.days.count == 1 && model.totalFreed == 250)
        #expect(model.undoAction(for: first.id) != nil)

        await model.putBack(session: first.id)

        #expect(FileManager.default.fileExists(atPath: home.path("Movies/a.mov").path))
        #expect(FileManager.default.fileExists(atPath: home.path("Movies/b.mov").path))
        #expect(!FileManager.default.fileExists(atPath: home.path("Movies/c.mov").path))
        #expect(model.totalFreed == 50 && model.undoAction(for: first.id) == nil && model.undoAction(for: second.id) != nil)
        #expect(model.message(for: first.id) == "Put back 2 items.")
    }
}
