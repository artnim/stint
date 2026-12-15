import XCTest
import GRDB
@testable import TimeCore

final class RecordingStoreTests: XCTestCase {
    var db: AppDatabase!
    override func setUpWithError() throws { db = try AppDatabase.inMemory() }
    private func add(_ from: String, _ to: String, app: String = "Rider", _ clue: Clue = .app) throws -> DesktopSpan {
        var s = DesktopSpan(startUTC: local(from), endUTC: local(to), app: app, clue: clue)
        try db.insertSpan(&s); return s
    }
    func testClueRoundTrip() throws {
        for clue: Clue in [.app, .folder("x"), .site("localhost:5005"), .repo("a/b", number: 7, branch: nil), .repo("a/b", number: nil, branch: "main")] {
            let s = try add("2026-12-15 09:00", "2026-12-15 10:00", clue)
            XCTAssertEqual(try db.spans(from: local("2026-12-15 00:00"), to: local("2026-12-16 00:00")).last?.clue, clue)
            try db.write { _ = try s.delete($0) }
        }
    }
    func testRemoveSplitsAtTheEdgesAndRestoreBringsItBack() throws {
        _ = try add("2026-12-15 09:00", "2026-12-15 12:00")
        let day = (local("2026-12-15 00:00"), local("2026-12-16 00:00"))
        let id = try XCTUnwrap(db.removeRecording(from: local("2026-12-15 10:00"), to: local("2026-12-15 11:00")))
        XCTAssertEqual(try db.spans(from: day.0, to: day.1).map { [hhmm($0.startUTC), hhmm($0.endUTC)] }, [["09:00", "10:00"], ["11:00", "12:00"]])
        XCTAssertEqual(try db.removals().map { hhmm($0.startUTC) }, ["10:00"])
        try db.restoreRecording(removedAt: id)
        XCTAssertEqual(try db.removals(), [])
        XCTAssertEqual(try db.spans(from: day.0, to: day.1).reduce(0) { $0 + $1.endUTC.timeIntervalSince($1.startUTC) }, 3 * 3600)
    }
    func testOneRemovalOverSeveralSpansIsOneLine() throws {
        _ = try add("2026-12-15 09:00", "2026-12-15 09:30"); _ = try add("2026-12-15 09:30", "2026-12-15 10:00", app: "Chrome")
        _ = try db.removeRecording(from: local("2026-12-15 09:00"), to: local("2026-12-15 10:00"))
        XCTAssertEqual(try db.removals().count, 1)
    }
    func testRemoveWithNothingInsideReturnsNil() throws {
        XCTAssertNil(try db.removeRecording(from: local("2026-12-15 09:00"), to: local("2026-12-15 10:00")))
    }
    func testPruneKeepsTheCurrentMonthAndTwoBefore() throws {
        _ = try add("2026-09-30 09:00", "2026-09-30 10:00"); _ = try add("2026-10-01 09:00", "2026-10-01 10:00")
        _ = try db.removeRecording(from: local("2026-09-30 09:00"), to: local("2026-09-30 10:00"))
        try db.pruneSpans(now: local("2026-12-15 12:00"), calendar: berlin)
        XCTAssertEqual(try db.read { try DesktopSpan.fetchAll($0) }.map { $0.startUTC }, [local("2026-10-01 09:00")])
    }
    func testNothingReachesTheOutbox() throws {
        let before = try db.pendingOutbox().count
        _ = try add("2026-12-15 09:00", "2026-12-15 10:00"); _ = try db.removeRecording(from: local("2026-12-15 09:00"), to: local("2026-12-15 10:00"))
        var p = Project(clientId: nil, name: "P"); try db.write { try p.insert($0) }
        try db.linkSite("localhost:5005", projectId: p.id!)
        XCTAssertEqual(try db.pendingOutbox().count, before)
        XCTAssertFalse(SyncTables.synced.contains("desktopSpan")); XCTAssertFalse(SyncTables.synced.contains("linkedSite"))
    }
    func testLinkSiteReplacesAndRejects() throws {
        var p = Project(clientId: nil, name: "P"), q = Project(clientId: nil, name: "Q")
        try db.write { try p.insert($0); try q.insert($0) }
        try db.linkSite("https://Staging.example.com/", projectId: p.id!); try db.linkSite("staging.example.com", projectId: q.id!)
        XCTAssertEqual(try db.linkedSites(), [LinkedSite(site: "staging.example.com", projectId: q.id!)])
        XCTAssertThrowsError(try db.linkSite(" ", projectId: p.id!))
    }
    func testRemoveSkipsASpanThatHasJustBegun() throws {
        _ = try add("2026-12-15 09:00", "2026-12-15 09:30"); _ = try add("2026-12-15 09:30", "2026-12-15 09:30", app: "Chrome")
        XCTAssertNotNil(try db.removeRecording(from: local("2026-12-15 09:00"), to: local("2026-12-15 10:00")))
        XCTAssertEqual(try db.read { try DesktopSpan.fetchAll($0) }.map { $0.removedAt == nil }, [false, true])
    }
}
