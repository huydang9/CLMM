import Darwin
import Foundation
import os
import Testing
@testable import DonDep

/// The walks removal relies on to find a Git repository or a signing key inside a folder must see everything inside it,
/// and refuse when they can't.
struct SafetyWalkTests {
    private func policy(_ home: TemporaryDirectory, allowing paths: [URL]) -> RemovalPolicy {
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        policy.allowedItems = Set(paths.map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        policy.gitTracking = GitTracking(runner: { _, _, _ in nil })
        return policy
    }

    @Test func aWalkSaysWhenItCouldNotReadEverything() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 10, to: "tree/open/file")
        try home.write(bytes: 10, to: "tree/locked/inner/file")
        #expect(FileWalk.walk(home.path("tree")) { _ in true })
        #expect(chmod(home.path("tree/locked").path, 0) == 0)
        defer { chmod(home.path("tree/locked").path, 0o755) }
        #expect(!FileWalk.walk(home.path("tree")) { _ in true })
        // A folder skipped on purpose, or a walk stopped on purpose, is not one it couldn't read.
        #expect(FileWalk.walk(home.path("tree")) { item in
            if item.name == "locked" { item.skipDescendants() }
            return true
        })
        // A root that can't be read is nothing read.
        #expect(!FileWalk.walk(home.path("tree/locked")) { _ in true })
        #expect(!FileWalk.walk(home.path("tree/missing")) { _ in true })
    }

    /// The Space map gives up a folder it hears nothing from; a big folder read the slow way must still be heard from.
    @Test func aFolderReadTheOtherWayStillBeats() throws {
        let root = try TemporaryDirectory()
        for index in 0 ..< 600 { try root.write(bytes: 1, to: "big/\(index)") }
        let reader = FileWalk.FolderReader()
        reader.usesBulk = false
        let beats = OSAllocatedUnfairLock(initialState: 0)
        let listing = try #require(root.path("big").path.withCString {
            reader.list($0, expecting: nil) { beats.withLock { $0 += 1 } }
        })
        #expect(listing.isFallback && listing.entries.count == 600 && listing.unreadEntries == 0)
        #expect(beats.withLock { $0 } == 600 / FileWalk.FolderReader.heartbeatEntries)
    }

    @Test func refusesNodeModulesWithAFolderItCantRead() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 200, to: "dev/app/package.json")
        try home.write(bytes: 200, to: "dev/app/package-lock.json")
        try home.write(bytes: 10, to: "dev/app/node_modules/pkg/locked/forked/.git/HEAD")
        let modules = home.path("dev/app/node_modules"), locked = home.path("dev/app/node_modules/pkg/locked")
        let policy = policy(home, allowing: [modules])
        #expect(policy.check(modules, scope: .junk, reviewed: Fingerprint(url: modules)) == .gitRepository)
        #expect(chmod(locked.path, 0) == 0)
        defer { chmod(locked.path, 0o755) }
        // The repository can't be seen any more; that must not make the folder look safe.
        #expect(policy.check(modules, scope: .junk, reviewed: Fingerprint(url: modules)) == .unreadableInside)
    }

    @Test func refusesBuildOutputWithAFolderItCantRead() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 200, to: "Code/pkg/Package.swift")
        try home.write(bytes: 300_000, to: "Code/pkg/.build/debug/artifact.bin")
        try home.write(bytes: 10, to: "Code/pkg/.build/locked/Distribution.p12")
        let build = home.path("Code/pkg/.build"), locked = home.path("Code/pkg/.build/locked")
        let policy = policy(home, allowing: [build])
        #expect(policy.check(build, scope: .projectBuild, reviewed: Fingerprint(url: build)) == .signingKey)
        #expect(chmod(locked.path, 0) == 0)
        defer { chmod(locked.path, 0o755) }
        #expect(BuildOutput.measure(build).isProtected)
        #expect(policy.check(build, scope: .projectBuild, reviewed: Fingerprint(url: build)) == .unreadableInside)
    }

    @Test func neverOpensAPemThatIsNotAFile() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 200, to: "Code/pkg/Package.swift")
        try home.write(bytes: 300_000, to: "Code/pkg/.build/debug/artifact.bin")
        let fifo = home.path("Code/pkg/.build/debug/server.pem").path
        #expect(mkfifo(fifo, 0o600) == 0)
        // Opening a FIFO for reading waits for a writer forever; the walk must not.
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<BuildOutput.Measurement?>(initialState: nil)
        Thread {
            let measured = BuildOutput.measure(home.path("Code/pkg/.build"))
            result.withLock { $0 = measured }
            done.signal()
        }.start()
        let finished = done.wait(timeout: .now() + 5) == .success
        if !finished {
            // Unblock the reader so the thread ends.
            let writer = open(fifo, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            _ = done.wait(timeout: .now() + 5)
        }
        #expect(finished)
        // Something that isn't a file can't be read to tell, so it counts as a key.
        #expect(result.withLock { $0 }?.containsSigningKey == true)
    }
}
