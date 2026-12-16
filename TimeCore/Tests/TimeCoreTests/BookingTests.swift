import XCTest
import GRDB
@testable import TimeCore

final class BookingTests: XCTestCase {
    private var db: AppDatabase!
    private var project = Project(clientId: nil, name: "P")
    private var repo = Repo(owner: "a", name: "b")
    private let now = local("2026-12-15 18:00")

    override func setUpWithError() throws {
        db = try AppDatabase.inMemory()
        try db.insert(&project)
        repo.projectId = project.id
        try db.insert(&repo)
    }

    private func at(_ time: String) -> Date { local("2026-12-15 \(time)") }
    private func booking(_ from: String, _ to: String) -> Booking {
        Booking(startUTC: at(from), endUTC: at(to), projectId: project.id, repoId: repo.id, issueNumber: 7, issueTitle: "Title", description: "#7: Title")
    }
    @discardableResult private func addEntry(_ from: String, _ to: String?) throws -> Entry {
        var e = Entry(projectId: project.id, description: "existing", startUTC: at(from), endUTC: to.map(at))
        try db.insert(&e)
        return try XCTUnwrap(db.entriesOverlapping(from: at(from), to: at("23:59"), now: now).first { $0.uuid == e.uuid })
    }
    private func entryCount() throws -> Int { try db.read { try Entry.fetchCount($0) } }
    private func openBlocks() throws -> [Block] {
        try db.blocks(from: at("00:00"), to: local("2026-12-16 00:00"), prompts: [], now: now, calendar: berlin)
    }
    private func record(_ from: String, _ to: String, _ clue: Clue = .app) throws {
        var s = DesktopSpan(startUTC: at(from), endUTC: at(to), app: "Rider", clue: clue)
        try db.insertSpan(&s)
    }
    private func assertOverlap(_ booking: Booking, with entry: Entry, line: UInt = #line) throws {
        let before = try entryCount()
        XCTAssertThrowsError(try db.book(booking, at: now), line: line) { XCTAssertEqual($0 as? RecordingError, .overlaps(entry), line: line) }
        XCTAssertEqual(try entryCount(), before, line: line)
    }

    func testBookWritesANormalSyncedEntry() throws {
        let before = try db.pendingOutbox().count
        let e = try db.book(booking("09:00:40", "09:30:50"), at: now)
        XCTAssertEqual([e.startUTC, e.endUTC], [at("09:00"), at("09:30")])
        XCTAssertEqual(e.projectId, project.id); XCTAssertEqual(e.repoId, repo.id)
        XCTAssertEqual(e.issueNumber, 7); XCTAssertEqual(e.issueTitle, "Title"); XCTAssertEqual(e.description, "#7: Title")
        XCTAssertEqual(try db.finishedEntries(from: at("00:00"), to: at("23:00")).map(\.uuid), [e.uuid])
        let added = try db.pendingOutbox().dropFirst(before)
        XCTAssertEqual(added.map(\.tableName), ["entry"])
        XCTAssertEqual(added.map(\.uuid), [e.uuid])
    }

    func testBookedTimeIsNoLongerOpenAndComesBackAfterDelete() throws {
        try record("09:00", "10:00")
        let block = try XCTUnwrap(openBlocks().first)
        let entry = try db.book(block.booking, at: now)
        XCTAssertEqual(try openBlocks(), [])
        try db.delete(entry)
        XCTAssertEqual(try openBlocks(), [block])
    }

    func testBookRefusesAnOverlap() throws {
        try assertOverlap(booking("09:00", "10:00"), with: addEntry("09:20", "09:40"))
    }
    func testBookRefusesAnOverlapWithTheRunningEntry() throws {
        let running = try addEntry("09:50", nil)
        try assertOverlap(booking("09:00", "10:00"), with: running)
        try assertOverlap(booking("20:00", "21:00"), with: running)   // later than now: it may still be running then
        XCTAssertNoThrow(try db.book(booking("09:00", "09:50"), at: now))
    }

    func testBookNextToAnEntryThatKeepsSeconds() throws {
        try addEntry("09:30", "10:00:40")
        for from in ["10:00:40", "10:00"] {
            let e = try db.book(booking(from, "10:30"), at: now)
            XCTAssertEqual(e.startUTC, at("10:01"))
            try db.delete(e)
        }
    }
    func testBookBetweenTwoEntriesKeepsBothEnds() throws {
        try addEntry("09:00", "10:00"); try addEntry("10:30:20", "11:00")
        let e = try db.book(booking("10:00", "10:30:20"), at: now)
        XCTAssertEqual([e.startUTC, e.endUTC], [at("10:00"), at("10:30")])
    }
    func testBookRefusesEndNotAfterStart() {
        XCTAssertThrowsError(try db.book(booking("09:00:10", "09:00:50"), at: now)) { XCTAssertEqual($0 as? RecordingError, .endNotAfterStart) }
    }
    func testDeletedEntriesDoNotBlock() throws {
        try db.delete(addEntry("09:00", "10:00"))
        XCTAssertNoThrow(try db.book(booking("09:00", "10:00"), at: now))
    }

    func testBlocksUseClosedIssuesFromTheWholeCache() throws {
        var issue = IssueCache(repoId: repo.id!, number: 1528, title: "Old", isPullRequest: false, state: "closed",
                               updatedAt: now.addingTimeInterval(-60 * 86400), assignedToMe: false)
        try db.insert(&issue)
        try record("09:00", "10:00", .repo("a/b", number: nil, branch: "fix/1528-x"))
        XCTAssertEqual(try openBlocks().map(\.issueNumber), [1528])
    }
    func testBlocksOfOneDayLeaveOutTheDayBefore() throws {
        var s = DesktopSpan(startUTC: local("2026-12-14 23:00"), endUTC: at("01:00"), app: "Rider", clue: .app)
        try db.insertSpan(&s)
        XCTAssertEqual(try openBlocks().map(\.startUTC), [at("00:00")])
    }

    func testBookingDescriptions() {
        func description(_ number: Int?, _ title: String?) -> String {
            Block(startUTC: now, endUTC: now, projectId: 1, repoId: 1, issueNumber: number, issueTitle: title, app: "X", clue: "", site: nil).booking.description
        }
        XCTAssertEqual(description(7, "Title"), "#7: Title")
        XCTAssertEqual(description(7, nil), "#7: ")
        XCTAssertEqual(description(nil, nil), "")
    }
}
