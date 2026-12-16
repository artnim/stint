import Foundation
import GRDB

/// What the mouse holds of an entry in the week view.
public enum DragPart { case start, end, move }

/// R33: `range` after dragging `part` by `minutes` on the wall clock and, for a move, by `days`.
/// Times land on 5 minutes. `day` is the column the mouse went down in; an edge stays inside it.
public func dragged(_ range: DateInterval, _ part: DragPart, minutes: Double, days: Int = 0, in day: DateInterval, calendar: Calendar) -> DateInterval {
    let step = 5.0, shortest = step * 60
    let still = abs(minutes) < step / 2   // back where it was: keep the exact time
    func snapped(_ date: Date, in day: DateInterval) -> Double {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        let minute = date >= day.end ? 1440 : Double(time.hour! * 60 + time.minute!)
        return min(max(((minute + minutes) / step).rounded() * step, 0), 1440)
    }
    func time(_ minute: Double, in day: DateInterval) -> Date {
        minute >= 1440 ? day.end : calendar.date(bySettingHour: Int(minute) / 60, minute: Int(minute) % 60, second: 0, of: day.start)!
    }
    switch part {
    case .start:
        guard !still else { return range }
        let latest = max(range.start, range.end - shortest)
        return DateInterval(start: min(time(snapped(range.start, in: day), in: day), latest), end: range.end)
    case .end:
        guard !still else { return range }
        let earliest = min(range.end, range.start + shortest)
        return DateInterval(start: range.start, end: max(time(snapped(range.end, in: day), in: day), earliest))
    case .move:
        let own = calendar.dateInterval(of: .day, for: range.start)!
        let target = calendar.dateInterval(of: .day, for: calendar.date(byAdding: .day, value: days, to: own.start)!)!
        guard !still else {
            return DateInterval(start: calendar.date(byAdding: .day, value: days, to: range.start)!, duration: range.duration)
        }
        // an entry that ends on its day does not slip over midnight
        let latest = range.end > own.end ? 1440 - step : max(0, 1440 - (range.duration / 60).rounded(.up))
        return DateInterval(start: time(min(snapped(range.start, in: own), latest), in: target), duration: range.duration)
    }
}

extension AppDatabase {
    /// R33: gives a finished entry new times and returns it as stored, for undoRetime. Refuses time booked on another
    /// entry, unless the two overlapped before. Next to an entry that keeps seconds, an overlap under a minute closes up.
    public func retime(_ entry: Entry, from newStart: Date, to newEnd: Date, at now: Date = Date()) throws -> Entry {
        try write { db in
            var row = try Self.unchanged(entry, db)
            let oldStart = row.startUTC, oldEnd = row.endUTC!
            var start = newStart, end = newEnd
            guard end > start else { throw RecordingError.endNotAfterStart }
            let length = end.timeIntervalSince(start)
            let isMove = start != oldStart && abs(length - oldEnd.timeIntervalSince(oldStart)) < 0.001
            func others() throws -> [Entry] {
                try Self.entries(db, overlapping: start, end, runningUntil: .distantFuture).filter {
                    $0.uuid != row.uuid && !($0.startUTC < oldEnd && ($0.endUTC ?? .distantFuture) > oldStart)
                }
            }
            if start != oldStart, let edge = try others().compactMap(\.endUTC).first(where: { $0 > start && $0 < start + 60 }) {
                start = edge
                if isMove { end = edge + length }
            }
            if end != oldEnd, let edge = try others().map(\.startUTC).first(where: { $0 < end && $0 > end - 60 }) {
                end = edge
                if isMove { start = edge - length }
            }
            guard end > start else { throw RecordingError.endNotAfterStart }
            if let other = try others().first { throw RecordingError.overlaps(other) }
            (row.startUTC, row.endUTC) = (start, end)
            try db.syncUpdate(&row, deviceId: deviceId, now: now)
            return try Self.stored(row, db)
        }
    }

    public func undoRetime(of original: Entry, retimed: Entry, at now: Date = Date()) throws {
        try write { db in
            _ = try Self.unchanged(retimed, db)
            var entry = original
            try db.syncUpdate(&entry, deviceId: deviceId, now: now)
        }
    }
}
