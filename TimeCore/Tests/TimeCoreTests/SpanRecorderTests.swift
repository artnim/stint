import XCTest
import GRDB
@testable import TimeCore

final class SpanRecorderTests: XCTestCase {
    private var db: AppDatabase!
    private var recorder: SpanRecorder!

    override func setUpWithError() throws {
        db = try AppDatabase.inMemory()
        recorder = try SpanRecorder(db: db)
    }

    private func at(_ time: String) -> Date { local("2026-12-15 \(time)") }
    private func rows() throws -> [DesktopSpan] {
        try db.read { try DesktopSpan.order(Column("startUTC")).fetchAll($0) }
    }
    /// A look every 5 s from `from` to `to`, both included.
    private func looks(from: String, to: String, app: String = "Rider", clue: Clue = .app) throws {
        var now = at(from)
        while now <= at(to) {
            try recorder.look(app: app, clue: clue, idle: 0, at: now)
            now += 5
        }
    }
    /// Looks every 5 s while the last input stays at `since`.
    private func idleLooks(from: String, to: String, since: String) throws {
        var now = at(from)
        while now <= at(to) {
            try recorder.look(app: "Rider", clue: .app, idle: now.timeIntervalSince(at(since)), at: now)
            now += 5
        }
    }

    func testOneSpanWhileNothingChanges() throws {
        try looks(from: "10:00", to: "10:10")
        XCTAssertEqual(try rows().count, 1)
        XCTAssertGreaterThanOrEqual(try rows()[0].endUTC, at("10:09:30"))
        try recorder.stop()
        XCTAssertEqual(try rows().map(\.startUTC), [at("10:00")])
        XCTAssertEqual(try rows().map(\.endUTC), [at("10:10")])
        XCTAssertEqual(try rows().map(\.endReason), [.stopped])
    }

    func testAChangeEndsTheSpanWhereTheNextBegins() throws {
        try looks(from: "10:00", to: "10:05")
        try looks(from: "10:05:05", to: "10:10", app: "Chrome")
        XCTAssertEqual(try rows().map(\.app), ["Rider", "Chrome"])
        XCTAssertEqual(try rows()[0].endReason, .next)
        XCTAssertEqual(try rows()[0].endUTC, at("10:05:05"))
        XCTAssertEqual(try rows()[1].startUTC, at("10:05:05"))
    }

    func testSameAppWithAnotherClueIsAnotherSpan() throws {
        try looks(from: "10:00", to: "10:05", app: "Chrome", clue: .site("localhost:5005"))
        try looks(from: "10:05:05", to: "10:10", app: "Chrome", clue: .repo("a/b", number: 7, branch: nil))
        XCTAssertEqual(try rows().map(\.clue), [.site("localhost:5005"), .repo("a/b", number: 7, branch: nil)])
    }

    func testIdleEndsAtTheLastInput() throws {
        try idleLooks(from: "10:00", to: "10:05", since: "10:00")
        XCTAssertEqual(try rows().map(\.endUTC), [at("10:00")])
        XCTAssertEqual(try rows().map(\.endReason), [.idle])
        try idleLooks(from: "10:05:05", to: "10:07", since: "10:00")
        XCTAssertEqual(try rows().map(\.endUTC), [at("10:00")])
    }

    /// The front app can change by itself during a pause; the span must not end before it begins.
    func testIdleNeverEndsBeforeTheStart() throws {
        try looks(from: "10:00", to: "10:01")
        try recorder.look(app: "Chrome", clue: .app, idle: 30, at: at("10:01:30"))
        try recorder.look(app: "Chrome", clue: .app, idle: 80, at: at("10:02:20"))
        try recorder.look(app: "Chrome", clue: .app, idle: 300, at: at("10:03:10"))
        XCTAssertEqual(try rows().last?.endReason, .idle)
        for row in try rows() { XCTAssertGreaterThanOrEqual(row.endUTC, row.startUTC) }
    }

    func testAfterIdleANewSpanBegins() throws {
        try looks(from: "09:50", to: "10:00")
        try idleLooks(from: "10:00:05", to: "10:07:55", since: "10:00")
        try looks(from: "10:08", to: "10:09")
        XCTAssertEqual(try rows().map(\.startUTC), [at("09:50"), at("10:08")])
        XCTAssertEqual(try rows()[0].endUTC, at("10:00"))
        XCTAssertEqual(try rows()[0].endReason, .idle)
    }

    func testLockDuringIdleMarksStopped() throws {
        try looks(from: "09:50", to: "10:00")
        try idleLooks(from: "10:00:05", to: "10:06", since: "10:00")
        XCTAssertEqual(try rows()[0].endReason, .idle)
        try recorder.stop()
        XCTAssertEqual(try rows()[0].endReason, .stopped)
        XCTAssertEqual(try rows()[0].endUTC, at("10:00"))
    }

    func testGapBetweenLooks() throws {
        try looks(from: "10:00", to: "10:01")
        try looks(from: "10:05", to: "10:06")
        XCTAssertEqual(try rows().map(\.startUTC), [at("10:00"), at("10:05")])
        XCTAssertEqual(try rows()[0].endUTC, at("10:01"))
        XCTAssertEqual(try rows()[0].endReason, .stopped)
    }

    func testGapDuringIdleMarksStopped() throws {
        try looks(from: "09:50", to: "10:00")
        try idleLooks(from: "10:00:05", to: "10:06", since: "10:00")
        try looks(from: "10:09", to: "10:10")
        XCTAssertEqual(try rows()[0].endReason, .stopped)
        XCTAssertEqual(try rows()[0].endUTC, at("10:00"))
    }

    func testNewRecorderMarksTheLastSpanStopped() throws {
        var old = DesktopSpan(startUTC: at("08:00"), endUTC: at("08:30"), app: "Rider", clue: .app, endReason: .idle)
        var last = DesktopSpan(startUTC: at("09:00"), endUTC: at("09:30"), app: "Rider", clue: .app, endReason: .idle)
        try db.insertSpan(&old); try db.insertSpan(&last)
        _ = try SpanRecorder(db: db)
        XCTAssertEqual(try rows().map(\.endReason), [.idle, .stopped])
    }

    func testRecordingContinuesAfterOpenSpanWasRemoved() throws {
        try looks(from: "10:00", to: "10:10")
        _ = try XCTUnwrap(db.removeRecording(from: at("10:00"), to: at("10:10")))
        try looks(from: "10:10:05", to: "10:20")
        try recorder.stop()
        let removed = try rows().filter { $0.removedAt != nil }, visible = try rows().filter { $0.removedAt == nil }
        XCTAssertEqual(removed.count, 1)
        XCTAssertLessThanOrEqual(removed[0].endUTC, at("10:10"))
        XCTAssertEqual(visible.count, 1)
        XCTAssertLessThanOrEqual(visible[0].startUTC, at("10:10:30"))
        XCTAssertGreaterThanOrEqual(visible[0].startUTC, at("10:10"))
        XCTAssertEqual(visible[0].endUTC, at("10:20"))
    }

    func testClockGoingBackwards() throws {
        try looks(from: "10:00", to: "10:01")
        try looks(from: "09:30", to: "09:31")
        XCTAssertEqual(try rows().map(\.startUTC), [at("09:30"), at("10:00")])
        for row in try rows() { XCTAssertGreaterThanOrEqual(row.endUTC, row.startUTC) }
    }

    /// Opening a pull request and reading it without touching anything is work from the moment it was opened.
    func testReadingRightAfterOpeningAPageCounts() throws {
        let pr = Clue.repo("a/b", number: 7, branch: nil)
        func chrome(_ from: String, _ to: String, since: String?) throws {
            var now = at(from)
            while now <= at(to) {
                try recorder.look(app: "Chrome", clue: pr, idle: since.map { now.timeIntervalSince(at($0)) } ?? 0, at: now)
                now += 5
            }
        }
        try looks(from: "10:00:03", to: "10:09:58")
        try chrome("10:10:03", "10:19:58", since: "10:10:00")
        try chrome("10:20:03", "10:30:03", since: nil)
        try recorder.stop()
        let blocks = try db.blocks(from: at("00:00"), to: at("23:00"), prompts: [], now: at("11:00"), calendar: berlin)
        XCTAssertEqual(blocks.map(\.clue), ["", "a/b #7"])
        XCTAssertEqual(blocks.map(\.startUTC), [at("10:00:03"), at("10:10:03")])
        XCTAssertEqual(blocks.map(\.endUTC), [at("10:10:03"), at("10:30:03")])
    }
}
