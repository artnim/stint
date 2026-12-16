import XCTest
@testable import TimeCore

final class RetimeTests: XCTestCase {
    private func at(_ time: String) -> Date { local(time.count > 8 ? time : "2026-12-15 \(time)") }

    // MARK: dragging

    private func drag(_ from: String, _ to: String, _ part: DragPart, _ minutes: Double, days: Int = 0, in day: String = "2026-12-15 12:00") -> [Date] {
        let r = dragged(DateInterval(start: at(from), end: at(to)), part, minutes: minutes, days: days,
                        in: berlin.dateInterval(of: .day, for: at(day))!, calendar: berlin)
        return [r.start, r.end]
    }

    func testEdgesLandOnFiveMinutesAndLeaveTheOtherEnd() {
        XCTAssertEqual(drag("09:02:20", "10:00:40", .start, 10), [at("09:10"), at("10:00:40")])
        XCTAssertEqual(drag("09:02:20", "10:00:40", .end, -13), [at("09:02:20"), at("09:45")])
    }
    func testEdgesStopBeforeTheOtherEndAndAtMidnight() {
        XCTAssertEqual(drag("09:00", "10:00", .start, 300), [at("09:55"), at("10:00")])
        XCTAssertEqual(drag("09:00", "10:00", .end, -300), [at("09:00"), at("09:05")])
        XCTAssertEqual(drag("09:00", "09:03", .start, 60), [at("09:00"), at("09:03")])   // already shorter than that
        XCTAssertEqual(drag("09:00", "10:00", .start, -900), [at("00:00"), at("10:00")])
        XCTAssertEqual(drag("09:00", "10:00", .end, 2000), [at("09:00"), at("2026-12-16 00:00")])
        XCTAssertEqual(drag("09:00", "2026-12-16 00:00", .end, -30), [at("09:00"), at("23:30")])
    }
    func testMoveKeepsTheLength() {
        XCTAssertEqual(drag("09:02:20", "10:00:40", .move, 10), [at("09:10"), at("10:08:20")])
        XCTAssertEqual(drag("09:00", "10:00", .move, -900), [at("00:00"), at("01:00")])
        XCTAssertEqual(drag("09:00", "10:00", .move, 2000), [at("23:00"), at("2026-12-16 00:00")])
        XCTAssertEqual(drag("22:00", "2026-12-16 01:00", .move, 60), [at("23:00"), at("2026-12-16 02:00")])
    }
    func testMoveToAnotherDayKeepsTheTime() {
        XCTAssertEqual(drag("09:02:20", "10:00:40", .move, 1, days: 2), [at("2026-12-17 09:02:20"), at("2026-12-17 10:00:40")])
        XCTAssertEqual(drag("09:00", "10:00", .move, 60, days: -1), [at("2026-12-14 10:00"), at("2026-12-14 11:00")])
        // over the change to summer time
        XCTAssertEqual(drag("2026-03-28 09:00", "2026-03-28 10:00", .move, 0, days: 1), [at("2026-03-29 09:00"), at("2026-03-29 10:00")])
        XCTAssertEqual(drag("2026-03-29 09:00", "2026-03-29 10:00", .end, 30, in: "2026-03-29 12:00"), [at("2026-03-29 09:00"), at("2026-03-29 10:30")])
    }
    func testNoMovementChangesNothing() {
        for part in [DragPart.start, .end, .move] {
            XCTAssertEqual(drag("09:02:20", "10:00:40", part, 2), [at("09:02:20"), at("10:00:40")])
        }
    }

    // MARK: storing

    private var db: AppDatabase!
    override func setUpWithError() throws { db = try AppDatabase.inMemory() }

    @discardableResult private func add(_ from: String, _ to: String?) throws -> Entry {
        var e = Entry(description: "A", startUTC: at(from), endUTC: to.map(at), tags: ["x"])
        try db.insert(&e)
        return try XCTUnwrap(db.read { try Entry.fetchOne($0, key: e.id) })
    }
    private func retime(_ e: Entry, _ from: String, _ to: String) throws -> [Date?] {
        let r = try db.retime(e, from: at(from), to: at(to))
        return [r.startUTC, r.endUTC]
    }
    private func assertRefused(_ e: Entry, _ from: String, _ to: String, _ error: RecordingError, line: UInt = #line) throws {
        XCTAssertThrowsError(try db.retime(e, from: at(from), to: at(to)), line: line) { XCTAssertEqual($0 as? RecordingError, error, line: line) }
        XCTAssertEqual(try db.read { try Entry.fetchOne($0, key: e.id) }, e, line: line)
    }

    func testRetimeChangesOnlyTheTimesIsSyncedAndUndone() throws {
        let e = try add("09:00:20", "10:00:40"), before = try db.pendingOutbox().count
        let r = try db.retime(e, from: at("09:30"), to: at("11:00"))
        XCTAssertEqual([r.startUTC, r.endUTC], [at("09:30"), at("11:00")])
        XCTAssertEqual([r.uuid, r.description] + r.tags, [e.uuid, "A", "x"])
        XCTAssertEqual(try db.pendingOutbox().dropFirst(before).map(\.uuid), [e.uuid])
        try db.undoRetime(of: e, retimed: r)
        let back = try XCTUnwrap(db.read { try Entry.fetchOne($0, key: e.id) })
        XCTAssertEqual([back.startUTC, back.endUTC], [e.startUTC, e.endUTC])
        XCTAssertThrowsError(try db.undoRetime(of: e, retimed: r)) { XCTAssertEqual($0 as? EntryError, .changed) }
    }
    func testRetimeRefusesAnOverlapAndAnEmptyRange() throws {
        let e = try add("09:00", "10:00"), next = try add("11:00", "12:00"), running = try add("15:00", nil)
        try assertRefused(e, "09:00", "11:30", .overlaps(next))
        try assertRefused(e, "08:00", "13:00", .overlaps(next))
        try assertRefused(e, "16:00", "17:00", .overlaps(running))
        try assertRefused(e, "10:00", "10:00", .endNotAfterStart)
        XCTAssertThrowsError(try db.retime(running, from: at("14:00"), to: at("15:00"))) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try retime(e, "09:00", "11:00"), [at("09:00"), at("11:00")])   // right up to it is fine
    }
    func testEntriesThatOverlappedBeforeCanBePulledApart() throws {
        let e = try add("09:00", "11:00"); try add("10:00", "12:00")
        XCTAssertEqual(try retime(e, "09:00", "10:30"), [at("09:00"), at("10:30")])
    }
    func testClosesUpToAnEntryThatKeepsSeconds() throws {
        try add("08:00", "09:00:40"); try add("12:00:10", "13:00")
        let e = try add("10:00", "10:30:30")
        XCTAssertEqual(try retime(e, "09:00", "10:30:30"), [at("09:00:40"), at("10:30:30")])   // only the edge
        let f = try XCTUnwrap(db.read { try Entry.fetchOne($0, key: e.id) })
        XCTAssertEqual(try retime(f, "09:00", "10:29:50"), [at("09:00:40"), at("10:30:30")])   // a move keeps its length
        let g = try XCTUnwrap(db.read { try Entry.fetchOne($0, key: e.id) })
        XCTAssertEqual(try retime(g, "10:30:30", "12:00:20"), [at("10:30:20"), at("12:00:10")])
    }
}
