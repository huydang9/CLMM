import Foundation
import Testing
@testable import DonDep

/// A home with one Android emulator laid out as Android Studio makes it.
private func emulatorHome(name: String = "Pixel_9", dataBytes: Int = 1_500_000) throws -> TemporaryDirectory {
    let home = try TemporaryDirectory()
    let avd = "\(AndroidEmulatorReport.folder)/\(name).avd"
    try home.write(bytes: 120, to: "\(AndroidEmulatorReport.folder)/\(name).ini",
                   text: "avd.ini.encoding=UTF-8\npath=\(home.path(avd).path)\npath.rel=avd/\(name).avd\ntarget=android-36\n")
    try home.write(bytes: 200, to: "\(avd)/config.ini", text: "avd.ini.displayname=Pixel 9 API 36\nhw.ramSize=2048\n")
    try home.write(bytes: dataBytes, to: "\(avd)/userdata-qemu.img.qcow2")
    try home.write(bytes: 90_000, to: "\(avd)/userdata-qemu.img")
    try home.write(bytes: 50_000, to: "\(avd)/encryptionkey.img.qcow2")
    try home.write(bytes: 180_000, to: "\(avd)/encryptionkey.img")
    try home.write(bytes: 200_000, to: "\(avd)/snapshots/default_boot/ram.bin")
    try home.write(bytes: 500_000, to: "\(avd)/sdcard.img")
    try home.write(bytes: 1_000, to: "\(avd)/hardware-qemu.ini")
    return home
}

private func fakeTrash(in home: TemporaryDirectory) throws -> @Sendable (URL) throws -> URL? {
    let trash = home.path(".Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    return { url in
        let destination = trash.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

struct AndroidEmulatorTests {
    private func report(_ home: TemporaryDirectory, open: [String] = []) -> AndroidEmulatorReport {
        AndroidEmulatorReport(home: home.url, openPaths: { _ in open })
    }

    @Test func listsEmulatorsFromTheirFiles() throws {
        // Only emulators of 100 MB or more are reported, so this one holds that much data.
        let home = try emulatorHome(dataBytes: 101_000_000)
        let emulator = try #require(report(home).list()?.first)
        #expect(emulator.name == "Pixel_9" && emulator.displayName == "Pixel 9 API 36" && emulator.system == "Android 36")
        #expect(emulator.size >= 102_000_000 && !emulator.isRunning)
        // The data disk, the overlays and the snapshots; never the SD card or the system's own key image.
        #expect(emulator.dataSize >= 101_300_000 && emulator.dataSize < 101_900_000)
        #expect(report(home).report()?.emulators.map(\.name) == ["Pixel_9"])
        #expect(AndroidEmulatorReport(home: home.path("nowhere")).list() == nil)
    }

    @Test func knowsWhenAnEmulatorRuns() throws {
        let home = try emulatorHome()
        // Lock files stay after the emulator quits, so only open files count.
        try home.write(bytes: 10, to: "\(AndroidEmulatorReport.folder)/Pixel_9.avd/multiinstance.lock")
        #expect(report(home).list()?.first?.isRunning == false)
        #expect(report(home, open: ["/x"]).list()?.first?.isRunning == true)
        #expect(report(home, open: ["/x"]).perform(.wipeData, on: "Pixel_9") == .refused("The emulator is running. Close it first."))
    }

    @Test func wipeDataTrashesOnlyTheDataDiskOverlaysAndSnapshots() throws {
        let home = try emulatorHome()
        let session = ActivitySession(module: .cleanup, log: ActivityLog(directory: home.path("activity")))
        #expect(report(home).perform(.wipeData, on: "Pixel_9", session: session, moveToTrash: try fakeTrash(in: home)) == .done)
        let avd = home.path("\(AndroidEmulatorReport.folder)/Pixel_9.avd")
        let left = Set(FileSize.children(of: avd).map(\.lastPathComponent))
        #expect(left == ["config.ini", "encryptionkey.img", "sdcard.img", "hardware-qemu.ini"])
        let trashed = Set(FileSize.children(of: home.path(".Trash")).map(\.lastPathComponent))
        #expect(trashed == ["userdata-qemu.img", "userdata-qemu.img.qcow2", "encryptionkey.img.qcow2", "snapshots"])
    }

    @Test func deleteTrashesTheFolderAndItsIni() throws {
        let home = try emulatorHome()
        #expect(report(home).perform(.delete, on: "Pixel_9", moveToTrash: try fakeTrash(in: home)) == .done)
        #expect(FileSize.children(of: home.path(AndroidEmulatorReport.folder)).isEmpty)
        #expect(Set(FileSize.children(of: home.path(".Trash")).map(\.lastPathComponent)) == ["Pixel_9.avd", "Pixel_9.ini"])
    }

    @Test func refusesNamesThatLeadElsewhere() throws {
        let home = try emulatorHome()
        for name in ["../x", ".hidden", "", "a/b", "Pixel_9;rm"] {
            #expect(report(home).perform(.delete, on: name) == .refused("This emulator can't be named safely."), "\(name)")
        }
        #expect(report(home).perform(.delete, on: "Gone") == .refused("It no longer exists."))
        #expect(AndroidEmulatorReport.system("android-36") == "Android 36")
    }
}
