import Foundation
import Observation
import SwiftUI

/// The removal history for the Activity screen and the Undo buttons, with Put Back.
@MainActor @Observable
final class ActivityModel {
    struct Session: Identifiable {
        let id: UUID
        let module: Module?
        let date: Date
        /// Newest first.
        let entries: [ActivityLog.Entry]

        /// Space still freed: what was removed minus what was put back.
        var freed: Int64 { entries.filter { !$0.isRestored }.reduce(0) { $0 + $1.size } }
        var restorable: [ActivityLog.Entry] { entries.filter(\.canPutBack) }
    }

    struct Day: Identifiable {
        let date: Date
        let sessions: [Session]

        var id: Date { date }
        var freed: Int64 { sessions.reduce(0) { $0 + $1.freed } }
    }

    /// Newest first.
    private(set) var entries: [ActivityLog.Entry] = []
    private(set) var hasLoaded = false
    /// Entries being put back right now.
    private(set) var restoring: Set<UUID> = []
    /// Why an entry could not be put back, from the last attempt.
    private(set) var problems: [UUID: String] = [:]
    /// Outcome of the last Put Back of each session, shown by the Undo buttons.
    private(set) var sessionMessages: [UUID: String] = [:]
    var lastMessage: String?

    @ObservationIgnored private let log: ActivityLog
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var isPreview = false

    init(log: ActivityLog = .shared) {
        self.log = log
        // Cleaner writes from background tasks; reload whenever the log changes.
        observer = NotificationCenter.default.addObserver(forName: ActivityLog.didChange, object: log, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.load() }
        }
        Task { await load() }
    }

    var isRestoring: Bool { !restoring.isEmpty }

    var sessions: [Session] {
        var order: [UUID] = []
        var grouped: [UUID: [ActivityLog.Entry]] = [:]
        for entry in entries {
            if grouped[entry.session] == nil { order.append(entry.session) }
            grouped[entry.session, default: []].append(entry)
        }
        return order.compactMap { id in
            guard let items = grouped[id], let first = items.first else { return nil }
            return Session(id: id, module: Module(rawValue: first.module), date: items.map(\.date).min() ?? first.date, entries: items)
        }
    }

    var days: [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        for session in sessions {
            let day = calendar.startOfDay(for: session.date)
            if let last = days.last, last.date == day {
                days[days.count - 1] = Day(date: day, sessions: last.sessions + [session])
            } else {
                days.append(Day(date: day, sessions: [session]))
            }
        }
        return days
    }

    var totalFreed: Int64 { entries.filter { !$0.isRestored }.reduce(0) { $0 + $1.size } }

    func load() async {
        guard !isPreview else { return }
        let log = log
        let loaded = await Task.detached { log.entries() }.value
        guard !isPreview else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            entries = loaded
            hasLoaded = true
        }
    }

    func isRestoring(_ entry: ActivityLog.Entry) -> Bool { restoring.contains(entry.id) }

    func putBack(_ targets: [ActivityLog.Entry]) async {
        let targets = targets.filter { $0.canPutBack && !restoring.contains($0.id) }
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.id))
        restoring.formUnion(ids)
        let log = log
        let result = await Task.detached { PutBack.restore(targets, log: log) }.value
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            restoring.subtract(ids)
            for id in result.restored { problems[id] = nil }
            for failure in result.failures { problems[failure.id] = failure.refusal.description }
        }
        let message = PutBack.summary(of: result)
        for session in Set(targets.map(\.session)) { sessionMessages[session] = message }
        lastMessage = message
        await load()
    }

    func putBack(session id: UUID) async {
        await putBack(entries.filter { $0.session == id })
    }

    /// An Undo action for a completion screen, while something of that session can still be put back.
    func undoAction(for session: UUID?) -> (() -> Void)? {
        guard let session, entries.contains(where: { $0.session == session && $0.canPutBack }) else { return nil }
        return { [weak self] in Task { await self?.putBack(session: session) } }
    }

    /// The result of putting a session back, which replaces the clean's own message.
    func message(for session: UUID?) -> String? {
        session.flatMap { sessionMessages[$0] }
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        isPreview = true
        entries = state == .intro ? [] : PreviewFixtures.activityEntries
        hasLoaded = true
        if state == .working, let first = sessions.first { restoring = Set(first.restorable.map(\.id)) }
        if state == .done {
            lastMessage = PutBack.summary(of: PutBack.Result(restored: [UUID(), UUID()], failures: [(UUID(), .originalOccupied)]))
            if let entry = entries.first(where: \.canPutBack) { problems[entry.id] = PutBack.Refusal.originalOccupied.description }
        }
    }
    #endif
}
