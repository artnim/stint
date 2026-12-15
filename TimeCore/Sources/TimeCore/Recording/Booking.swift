import Foundation
import GRDB

/// What becomes an entry when a block is booked (R29).
public struct Booking: Equatable {
    public var startUTC: Date
    public var endUTC: Date
    public var projectId: Int64?
    public var repoId: Int64?
    public var issueNumber: Int?
    public var issueTitle: String?
    public var description: String

    public init(startUTC: Date, endUTC: Date, projectId: Int64?, repoId: Int64?, issueNumber: Int?, issueTitle: String?, description: String) {
        self.startUTC = startUTC; self.endUTC = endUTC; self.projectId = projectId; self.repoId = repoId
        self.issueNumber = issueNumber; self.issueTitle = issueTitle; self.description = description
    }
}

extension Block {
    public var booking: Booking {
        Booking(startUTC: startUTC, endUTC: endUTC, projectId: projectId, repoId: repoId, issueNumber: issueNumber,
                issueTitle: issueTitle, description: issueNumber.map { "#\($0): \(issueTitle ?? "")" } ?? "")
    }
}

extension AppDatabase {
    /// Entries that overlap [from, to), oldest first; a running one lasts until `now`.
    public func entriesOverlapping(from: Date, to: Date, now: Date = Date()) throws -> [Entry] {
        try read { try Self.entries($0, overlapping: from, to, runningUntil: now) }
    }

    private static func entries(_ db: Database, overlapping from: Date, _ to: Date, runningUntil: Date) throws -> [Entry] {
        let running: SQLExpression = Column("endUTC") == nil   // typed: next to a Bool, Swift would compare the Column itself
        return try Entry.filter(Column("deletedAt") == nil && Column("startUTC") < to)
            .filter(runningUntil > from ? Column("endUTC") > from || running : Column("endUTC") > from)
            .order(Column("startUTC")).fetchAll(db)
    }

    /// Open blocks in [from, to), computed from the recordings, the entries and everything that names projects and issues.
    public func blocks(from: Date, to: Date, prompts: [ActivityLine], now: Date, calendar: Calendar) throws -> [Block] {
        let input = try read { db -> BlockInput in
            let spans = try DesktopSpan.filter(Column("startUTC") < to && Column("endUTC") > from && Column("endUTC") > Column("startUTC")).fetchAll(db)
            let first = min(from, spans.map(\.startUTC).min() ?? from), last = max(to, spans.map(\.endUTC).max() ?? to)
            return BlockInput(spans: spans, entries: try Self.entries(db, overlapping: first, last, runningUntil: now),
                              projects: try Project.fetchAll(db), repos: try Repo.fetchAll(db), issues: try IssueCache.fetchAll(db),
                              sites: try LinkedSite.fetchAll(db), prompts: prompts, now: now, calendar: calendar)
        }
        return BlockBuilder.blocks(input).filter { $0.startUTC < to && $0.endUTC > from }
    }

    /// Creates a finished entry on whole minutes. Refuses a range that overlaps another entry, in the same transaction.
    @discardableResult
    public func book(_ booking: Booking, at now: Date = Date()) throws -> Entry {
        func minute(_ date: Date) -> Date {
            Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        }
        return try write { db in
            var start = minute(booking.startUTC)
            let end = minute(booking.endUTC)
            let next = start + 60
            // an entry that ends within this minute keeps its seconds, so the booking begins with the next one
            if try !Entry.filter(Column("deletedAt") == nil && Column("endUTC") > start && Column("endUTC") < next).isEmpty(db) { start = next }
            guard end > start else { throw RecordingError.endNotAfterStart }
            if let other = try Self.entries(db, overlapping: start, end, runningUntil: .distantFuture).first { throw RecordingError.overlaps(other) }
            var entry = Entry(projectId: booking.projectId, description: booking.description, startUTC: start, endUTC: end,
                              repoId: booking.repoId, issueNumber: booking.issueNumber, issueTitle: booking.issueTitle)
            try db.syncInsert(&entry, deviceId: deviceId, now: now)
            return entry
        }
    }
}
