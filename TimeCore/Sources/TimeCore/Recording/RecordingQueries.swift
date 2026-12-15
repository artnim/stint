import Foundation
import GRDB

public enum RecordingError: Error, Equatable {
    case invalidSite(String)
    case endNotAfterStart
    case overlaps(Entry)
}

/// Desktop recordings and linked sites: plain local rows, never stamped and never in the outbox.
extension AppDatabase {
    public func insertSpan(_ span: inout DesktopSpan) throws {
        try write { try span.insert($0) }
    }

    /// Returns false when the row is gone or removed; then nothing was written. Never ends a span before its start.
    public func updateSpan(id: Int64, endUTC: Date, endReason: DesktopSpan.EndReason) throws -> Bool {
        try write { db in
            guard var span = try DesktopSpan.fetchOne(db, key: id), span.removedAt == nil else { return false }
            span.endUTC = max(span.startUTC, endUTC)
            span.endReason = endReason
            try span.update(db)
            return true
        }
    }

    /// Spans that overlap [from, to) and are not removed, oldest first.
    public func spans(from: Date, to: Date) throws -> [DesktopSpan] {
        try read { try Self.visibleSpans($0, from: from, to: to) }
    }

    private static func visibleSpans(_ db: Database, from: Date, to: Date) throws -> [DesktopSpan] {
        try DesktopSpan.filter(Column("removedAt") == nil && Column("startUTC") < to && Column("endUTC") > from
                && Column("endUTC") > Column("startUTC"))
            .order(Column("startUTC"), Column("id")).fetchAll(db)
    }

    /// R30: hides everything recorded in [from, to). Spans that stick out are split; the last part keeps the row,
    /// so a span that is still being recorded goes on. Returns the removal's id, nil when nothing was recorded there.
    public func removeRecording(from: Date, to: Date, at now: Date = Date()) throws -> Date? {
        try write { db in
            let spans = try Self.visibleSpans(db, from: from, to: to)
            for span in spans {
                var parts: [DesktopSpan] = []
                func add(_ start: Date, _ end: Date, removed: Bool) {
                    guard start < end else { return }
                    var part = span
                    part.id = nil; part.startUTC = start; part.endUTC = end
                    part.endReason = .next; part.removedAt = removed ? now : nil
                    parts.append(part)
                }
                add(span.startUTC, from, removed: false)
                add(max(span.startUTC, from), min(span.endUTC, to), removed: true)
                add(to, span.endUTC, removed: false)
                parts[parts.count - 1].id = span.id
                parts[parts.count - 1].endReason = span.endReason
                for var part in parts { try part.save(db) }
            }
            return spans.isEmpty ? nil : now
        }
    }

    public func restoreRecording(removedAt: Date) throws {
        try write { db in
            _ = try DesktopSpan.filter(Column("removedAt") == removedAt).updateAll(db, Column("removedAt").set(to: nil))
        }
    }

    /// One item per click on ×, newest first.
    public func removals() throws -> [Removal] {
        let removed = try read { try DesktopSpan.filter(Column("removedAt") != nil).order(Column("startUTC")).fetchAll($0) }
        return Dictionary(grouping: removed, by: { $0.removedAt! }).map { removedAt, spans in
            let longest = spans.max { $0.endUTC.timeIntervalSince($0.startUTC) < $1.endUTC.timeIntervalSince($1.startUTC) }!
            return Removal(removedAt: removedAt, startUTC: spans[0].startUTC, endUTC: spans.map(\.endUTC).max()!,
                           label: [longest.clue.text, longest.app].filter { !$0.isEmpty }.joined(separator: ", "))
        }.sorted { $0.removedAt > $1.removedAt }
    }

    /// R31: keeps the current month and the two before it, removed recordings included.
    public func pruneSpans(now: Date, calendar: Calendar) throws {
        let cutoff = windowStart(now: now, calendar: calendar)
        try write { _ = try DesktopSpan.filter(Column("startUTC") < cutoff).deleteAll($0) }
    }

    public func linkedSites() throws -> [LinkedSite] {
        try read { try LinkedSite.order(Column("site")).fetchAll($0) }
    }

    /// R27: links a site to a project, replacing an earlier link.
    public func linkSite(_ input: String, projectId: Int64) throws {
        guard let site = LinkedSite.normalize(input) else { throw RecordingError.invalidSite(input) }
        try write { try LinkedSite(site: site, projectId: projectId).save($0) }
    }

    public func unlinkSite(_ site: String) throws {
        try write { _ = try LinkedSite.deleteOne($0, key: site) }
    }
}
