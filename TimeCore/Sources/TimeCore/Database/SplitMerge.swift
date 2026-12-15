import Foundation
import GRDB

public enum EntryError: Error, Equatable {
    case splitOutside   // the split time is not inside the entry
    case changed        // edited, deleted or synced since it was shown
}

extension AppDatabase {
    /// R32: ends `entry` at the start of `second` (cut to the minute) and adds the rest as a new entry with the
    /// project, issue and text of `second` and the same tags. Returns the new entry.
    public func split(_ entry: Entry, second: Booking, at now: Date = Date()) throws -> Entry {
        let time = Date(timeIntervalSinceReferenceDate: (second.startUTC.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        return try write { db in
            var first = try Self.unchanged(entry, db)
            guard let end = first.endUTC, time > first.startUTC, time < end else { throw EntryError.splitOutside }
            first.endUTC = time
            try db.syncUpdate(&first, deviceId: deviceId, now: now)
            var rest = Entry(projectId: second.projectId, description: second.description, startUTC: time, endUTC: end, repoId: second.repoId,
                             issueNumber: second.issueNumber, issueTitle: second.issueTitle, tags: first.tags)
            try db.syncInsert(&rest, deviceId: deviceId, now: now)
            return rest
        }
    }

    public func undoSplit(of original: Entry, added: Entry, at now: Date = Date()) throws {
        try write { db in
            try restore(original, db, now)
            if var rest = try Entry.fetchOne(db, key: added.id), rest.deletedAt == nil {
                try db.syncTombstone(&rest, deviceId: deviceId, now: now)
            }
        }
    }

    /// The next entry of the same day, when it is finished and has the same project.
    public func mergePartner(of entry: Entry, calendar: Calendar) throws -> Entry? {
        guard entry.endUTC != nil else { return nil }
        let next = try read { db in
            try Entry.filter(Column("deletedAt") == nil && Column("uuid") != entry.uuid && Column("startUTC") >= entry.startUTC)
                .order(Column("startUTC"), Column("id")).fetchOne(db)
        }
        guard let next, next.endUTC != nil, next.projectId == entry.projectId,
              calendar.isDate(next.startUTC, inSameDayAs: entry.startUTC) else { return nil }
        return next
    }

    /// R32: `first` grows to the end of `second`, a gap between them included, and `second` is deleted.
    /// The first issue stays; differing texts and all tags are kept.
    public func merge(_ first: Entry, with second: Entry, at now: Date = Date()) throws -> Entry {
        try write { db in
            var a = try Self.unchanged(first, db), b = try Self.unchanged(second, db)
            a.endUTC = max(a.endUTC!, b.endUTC!)
            if a.description.isEmpty {
                a.description = b.description
            } else if !b.description.isEmpty, !", \(a.description), ".contains(", \(b.description), ") {
                a.description += ", \(b.description)"
            }
            if a.issueNumber == nil, b.issueNumber != nil {
                (a.repoId, a.issueNumber, a.issueTitle) = (b.repoId, b.issueNumber, b.issueTitle)
            }
            a.tags += b.tags.filter { !a.tags.contains($0) }
            try db.syncUpdate(&a, deviceId: deviceId, now: now)
            try db.syncTombstone(&b, deviceId: deviceId, now: now)
            return a
        }
    }

    /// The second entry comes back as a new one: a synced deletion wins over later edits (R4).
    public func undoMerge(of first: Entry, and second: Entry, at now: Date = Date()) throws {
        try write { db in
            try restore(first, db, now)
            var copy = second
            copy.id = nil
            copy.uuid = UUID().uuidString
            copy.importedKey = nil   // still held by the deleted row
            try db.syncInsert(&copy, deviceId: deviceId, now: now)
        }
    }

    private func restore(_ original: Entry, _ db: Database, _ now: Date) throws {
        guard let row = try Entry.fetchOne(db, key: original.id), row.deletedAt == nil else { throw EntryError.changed }
        var entry = original
        try db.syncUpdate(&entry, deviceId: deviceId, now: now)
    }

    /// The stored row, if it is finished and still what the user saw.
    private static func unchanged(_ entry: Entry, _ db: Database) throws -> Entry {
        guard let row = try Entry.fetchOne(db, key: entry.id), row == entry, row.deletedAt == nil, row.endUTC != nil else { throw EntryError.changed }
        return row
    }
}
