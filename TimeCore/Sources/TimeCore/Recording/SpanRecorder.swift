import Foundation
import GRDB

/// Turns looks at the front window into stored spans (R24, R25). Not thread-safe: use it from one queue.
public final class SpanRecorder {
    public static let idleLimit: TimeInterval = 300
    public static let maxGap: TimeInterval = 60
    public static let writeEvery: TimeInterval = 30

    public let db: AppDatabase
    private enum State { case stopped, recording(Open), idle(id: Int64, end: Date) }
    private struct Open { var id: Int64; var app: String; var clue: Clue; var written: Date }
    private var state = State.stopped
    private var lastLook = Date.distantPast

    /// Marks the newest span as stopped, so a pause before a quit or crash is never bridged.
    public init(db: AppDatabase) throws {
        self.db = db
        if let last = try db.read({ try DesktopSpan.order(Column("startUTC").desc).fetchOne($0) }), let id = last.id {
            _ = try db.updateSpan(id: id, endUTC: last.endUTC, endReason: .stopped)
        }
    }

    public func look(app: String, clue: Clue, idle: TimeInterval, at now: Date) throws {
        // asleep, hung, or the clock was set back
        if now < lastLook || now.timeIntervalSince(lastLook) > Self.maxGap { try stop() }
        let previous = lastLook
        lastLook = now

        if idle >= Self.idleLimit {
            guard case .recording(let open) = state else { return }
            let end = now.addingTimeInterval(-idle)
            _ = try db.updateSpan(id: open.id, endUTC: end, endReason: .idle)
            state = .idle(id: open.id, end: end)
            return
        }
        guard case .recording(var open) = state else { return try begin(app, clue, from: now, to: now) }
        if open.app != app || open.clue != clue {
            _ = try db.updateSpan(id: open.id, endUTC: now, endReason: .next)
            try begin(app, clue, from: now, to: now)
        } else if now.timeIntervalSince(open.written) >= Self.writeEvery {
            if try db.updateSpan(id: open.id, endUTC: now, endReason: .next) {
                open.written = now
                state = .recording(open)
            } else {   // removed with × while it was being recorded
                try begin(app, clue, from: previous, to: now)
            }
        }
    }

    /// Lock, sleep, user switch, switched off, quit: ends the open span at the last look.
    public func stop() throws {
        switch state {
        case .stopped: return
        case .recording(let open): _ = try db.updateSpan(id: open.id, endUTC: lastLook, endReason: .stopped)
        case .idle(let id, let end): _ = try db.updateSpan(id: id, endUTC: end, endReason: .stopped)
        }
        state = .stopped
    }

    private func begin(_ app: String, _ clue: Clue, from start: Date, to now: Date) throws {
        var span = DesktopSpan(startUTC: start, endUTC: now, app: app, clue: clue)
        try db.insertSpan(&span)
        state = .recording(Open(id: span.id!, app: app, clue: clue, written: now))
    }
}
