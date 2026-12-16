import Foundation
import GRDB

public enum EntryError: Error, Equatable {
    case splitOutside   // the split time is not inside the entry
    case changed        // edited, deleted or synced since it was shown
}

extension AppDatabase {
    /// R32: ends `entry` at the start of `second` (cut to the minute) and adds the rest as a new entry with the
    /// project, issue and text of `second` and the same tags. Returns both as stored, for undoSplit.
    public func split(_ entry: Entry, second: Booking, at now: Date = Date()) throws -> (first: Entry, second: Entry) {
        let time = Date(timeIntervalSinceReferenceDate: (second.startUTC.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        return try write { db in
            var first = try Self.unchanged(entry, db)
            guard let end = first.endUTC, time > first.startUTC, time < end else { throw EntryError.splitOutside }
            first.endUTC = time
            try db.syncUpdate(&first, deviceId: deviceId, now: now)
            var rest = Entry(projectId: second.projectId, description: second.description, startUTC: time, endUTC: end, repoId: second.repoId,
                             issueNumber: second.issueNumber, issueTitle: second.issueTitle, tags: first.tags)
            try db.syncInsert(&rest, deviceId: deviceId, now: now)
            return (try Self.stored(first, db), try Self.stored(rest, db))
        }
    }

    public func undoSplit(of original: Entry, parts: (first: Entry, second: Entry), at now: Date = Date()) throws {
        try write { db in
            _ = try Self.unchanged(parts.first, db)
            var rest = try Self.unchanged(parts.second, db), entry = original
            try db.syncUpdate(&entry, deviceId: deviceId, now: now)
            try db.syncTombstone(&rest, deviceId: deviceId, now: now)
        }
    }

    /// The next entry of the same day, when it is finished, has the same project and nothing else is booked in between.
    public func mergePartner(of entry: Entry, calendar: Calendar) throws -> Entry? {
        guard entry.endUTC != nil else { return nil }
        return try read { db in
            let next = try Entry.filter(Column("deletedAt") == nil && Column("uuid") != entry.uuid && Column("startUTC") >= entry.startUTC)
                .order(Column("startUTC"), Column("id")).fetchOne(db)
            guard let next, next.endUTC != nil, next.projectId == entry.projectId,
                  calendar.isDate(next.startUTC, inSameDayAs: entry.startUTC), try Self.gapIsFree(entry, next, db) else { return nil }
            return next
        }
    }

    /// R32: `first` grows to the end of `second`, a gap between them included, and `second` is deleted.
    /// The first issue stays; differing texts and all tags are kept.
    public func merge(_ first: Entry, with second: Entry, at now: Date = Date()) throws -> Entry {
        try write { db in
            var a = try Self.unchanged(first, db), b = try Self.unchanged(second, db)
            guard try Self.gapIsFree(a, b, db) else { throw EntryError.changed }
            a.endUTC = max(a.endUTC!, b.endUTC!)
            func contains(_ text: String, _ part: String) -> Bool { part.isEmpty || ", \(text), ".contains(", \(part), ") }
            if contains(b.description, a.description) {
                a.description = b.description
            } else if !contains(a.description, b.description) {
                a.description += ", \(b.description)"
            }
            if a.issueNumber == nil, b.issueNumber != nil {
                (a.repoId, a.issueNumber, a.issueTitle) = (b.repoId, b.issueNumber, b.issueTitle)
            }
            a.tags += b.tags.filter { !a.tags.contains($0) }
            try db.syncUpdate(&a, deviceId: deviceId, now: now)
            try db.syncTombstone(&b, deviceId: deviceId, now: now)
            return try Self.stored(a, db)
        }
    }

    /// The second entry comes back as a new one: a synced deletion wins over later edits (R4).
    public func undoMerge(of first: Entry, and second: Entry, merged: Entry, at now: Date = Date()) throws {
        try write { db in
            _ = try Self.unchanged(merged, db)
            var entry = first
            try db.syncUpdate(&entry, deviceId: deviceId, now: now)
            var copy = second
            copy.id = nil
            copy.uuid = UUID().uuidString
            copy.importedKey = nil   // still held by the deleted row
            try db.syncInsert(&copy, deviceId: deviceId, now: now)
        }
    }

    /// Merging would book the gap twice when a third entry lies in it.
    private static func gapIsFree(_ first: Entry, _ second: Entry, _ db: Database) throws -> Bool {
        guard let end = first.endUTC, end < second.startUTC else { return true }
        return try entries(db, overlapping: end, second.startUTC, runningUntil: .distantFuture)
            .allSatisfy { $0.uuid == first.uuid || $0.uuid == second.uuid }
    }

    /// The row as a later read returns it: the database keeps milliseconds, the record in memory has more.
    private static func stored(_ entry: Entry, _ db: Database) throws -> Entry {
        guard let row = try Entry.fetchOne(db, key: entry.id) else { throw EntryError.changed }
        return row
    }

    /// The stored row, if it is finished and still what the user saw.
    private static func unchanged(_ entry: Entry, _ db: Database) throws -> Entry {
        guard let row = try Entry.fetchOne(db, key: entry.id), row == entry, row.deletedAt == nil, row.endUTC != nil else { throw EntryError.changed }
        return row
    }
}
