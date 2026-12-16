import XCTest
@testable import TimeCore

final class SplitMergeTests: XCTestCase {
    private var db: AppDatabase!
    private var p = Project(clientId: nil, name: "P"), q = Project(clientId: nil, name: "Q")

    override func setUpWithError() throws {
        db = try AppDatabase.inMemory()
        try db.insert(&p); try db.insert(&q)
    }
    private func at(_ time: String) -> Date { local(time.count > 8 ? time : "2026-12-15 \(time)") }
    @discardableResult
    private func add(_ from: String, _ to: String?, _ text: String = "A", project: Project? = nil, issue: Int? = nil, tags: [String] = []) throws -> Entry {
        var e = Entry(projectId: (project ?? p).id, description: text, startUTC: at(from), endUTC: to.map(at), issueNumber: issue,
                      issueTitle: issue.map { "Title \($0)" }, tags: tags)
        try db.insert(&e)
        return try stored(e)
    }
    private func stored(_ e: Entry) throws -> Entry { try XCTUnwrap(db.read { try Entry.fetchOne($0, key: e.id) }) }
    private func all() throws -> [Entry] { try db.entries(from: at("2026-12-01 00:00"), to: at("2026-12-31 00:00")) }
    private func times() throws -> [String] { try all().map { "\(hhmm($0.startUTC))–\($0.endUTC.map(hhmm) ?? "") \($0.description)" } }
    private func second(of e: Entry, at time: String, text: String? = nil) -> Booking {
        Booking(startUTC: at(time), endUTC: e.endUTC ?? e.startUTC, projectId: e.projectId, repoId: e.repoId, issueNumber: e.issueNumber,
                issueTitle: e.issueTitle, description: text ?? e.description)
    }

    // MARK: split

    func testSplitKeepsTheTotalAndTheFirstPart() throws {
        let e = try add("09:00:20", "11:00:40", issue: 7, tags: ["x"])
        let before = try db.pendingOutbox().count
        var part = second(of: e, at: "10:15:30", text: "B")
        part.projectId = q.id; part.issueNumber = nil; part.issueTitle = nil
        let added = try db.split(e, second: part).second
        let rows = try all()
        XCTAssertEqual(rows.map(\.startUTC), [at("09:00:20"), at("10:15")])
        XCTAssertEqual(rows.map(\.endUTC), [at("10:15"), at("11:00:40")])
        XCTAssertEqual(rows.map(\.description), ["A", "B"])
        XCTAssertEqual(rows.map(\.projectId), [p.id, q.id])
        XCTAssertEqual(rows.map(\.issueNumber), [7, nil])
        XCTAssertEqual(rows.map(\.tags), [["x"], ["x"]])
        XCTAssertEqual(rows.map(\.uuid), [e.uuid, added.uuid])
        XCTAssertEqual(Set(try db.pendingOutbox().dropFirst(before).map(\.uuid)), [e.uuid, added.uuid])
    }
    func testSplitRefusesATimeOutside() throws {
        let e = try add("09:00", "11:00")
        for time in ["09:00", "11:00", "08:00", "12:00"] {
            XCTAssertThrowsError(try db.split(e, second: second(of: e, at: time)), time) { XCTAssertEqual($0 as? EntryError, .splitOutside) }
        }
        XCTAssertEqual(try all(), [e])
    }
    func testSplitRefusesARunningOrChangedEntry() throws {
        let running = try add("12:00", nil)
        XCTAssertThrowsError(try db.split(running, second: second(of: running, at: "13:00"))) { XCTAssertEqual($0 as? EntryError, .changed) }
        let e = try add("09:00", "11:00")
        var edited = e; edited.endUTC = at("10:00"); try db.update(edited)   // on another device, say
        XCTAssertThrowsError(try db.split(e, second: second(of: e, at: "09:30"))) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try times(), ["09:00–10:00 A", "12:00– A"])
    }
    func testUndoSplit() throws {
        let e = try add("09:00", "11:00")
        let parts = try db.split(e, second: second(of: e, at: "10:00", text: "B"))
        try db.undoSplit(of: e, parts: parts)
        XCTAssertEqual(try times(), ["09:00–11:00 A"])
    }
    func testUndoSplitRefusesWhenAPartWasEdited() throws {
        let e = try add("09:00", "10:00")
        let parts = try db.split(e, second: second(of: e, at: "09:30", text: "B"))
        var edited = parts.second; edited.endUTC = at("13:00"); try db.update(edited)
        XCTAssertThrowsError(try db.undoSplit(of: e, parts: parts)) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try times(), ["09:00–09:30 A", "09:30–13:00 B"])
    }

    // MARK: merge

    func testMergePartner() throws {
        let a = try add("09:00", "10:00"), b = try add("10:12", "11:00", "B"), other = try add("11:00", "12:00", project: q)
        let late = try add("22:00", "23:00"); try add("2026-12-16 08:00", "2026-12-16 09:00"); try add("2026-12-16 10:00", nil)
        XCTAssertEqual(try db.mergePartner(of: a, calendar: berlin), b)
        XCTAssertNil(try db.mergePartner(of: b, calendar: berlin), "another project comes next")
        XCTAssertNil(try db.mergePartner(of: other, calendar: berlin), "another project comes next")
        XCTAssertNil(try db.mergePartner(of: late, calendar: berlin), "the next one is tomorrow")
        let lastOfDay = try XCTUnwrap(all().first { $0.startUTC == at("2026-12-16 08:00") })
        XCTAssertNil(try db.mergePartner(of: lastOfDay, calendar: berlin), "the next one is running")
        try db.delete(b)
        XCTAssertNil(try db.mergePartner(of: a, calendar: berlin))
    }
    func testMergeCoversTheGapAndKeepsBothTexts() throws {
        let a = try add("09:00", "10:00", "A", issue: 7, tags: ["x", "y"]), b = try add("10:12", "11:00", "B", issue: 8, tags: ["y", "z"])
        let merged = try db.merge(a, with: b)
        XCTAssertEqual(try times(), ["09:00–11:00 A, B"])
        XCTAssertEqual(merged.uuid, a.uuid)
        XCTAssertEqual(merged.issueNumber, 7)
        XCTAssertEqual(merged.tags, ["x", "y", "z"])
        XCTAssertEqual(try db.pendingOutbox().suffix(2).map(\.op), ["upsert", "delete"])
    }
    func testMergeTextsAndIssue() throws {
        func merged(_ first: String, _ second: String, issue: Int? = nil) throws -> Entry {
            for e in try all() { try db.delete(e) }
            return try db.merge(add("09:00", "10:00", first), with: add("10:00", "11:00", second, issue: issue))
        }
        XCTAssertEqual(try merged("A", "A").description, "A")
        XCTAssertEqual(try merged("A", "").description, "A")
        XCTAssertEqual(try merged("", "B").description, "B")
        XCTAssertEqual(try merged("A, B", "B").description, "A, B")
        XCTAssertEqual(try merged("A", "A, B").description, "A, B")
        XCTAssertEqual(try merged("A", "B", issue: 8).issueNumber, 8, "the only issue is not lost")
    }
    func testMergeOfOverlappingEntriesKeepsTheLaterEnd() throws {
        _ = try db.merge(add("09:00", "12:00"), with: add("10:00", "11:00"))
        XCTAssertEqual(try times(), ["09:00–12:00 A"])
    }
    func testNoMergeAcrossTimeBookedOnAnotherEntry() throws {
        try add("08:00", "11:30", "Q", project: q)
        let a = try add("09:00", "10:00"), b = try add("12:00", "13:00", "B")
        XCTAssertNil(try db.mergePartner(of: a, calendar: berlin))
        XCTAssertThrowsError(try db.merge(a, with: b)) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try all().count, 3)
    }
    func testUndoMergeRefusesWhenTheEntryWasEdited() throws {
        let a = try add("09:00", "10:00"), b = try add("10:00", "11:00", "B")
        let merged = try db.merge(a, with: b)
        var edited = merged; edited.endUTC = at("13:00"); try db.update(edited)
        XCTAssertThrowsError(try db.undoMerge(of: a, and: b, merged: merged)) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try times(), ["09:00–13:00 A, B"])
    }
    func testMergeRefusesAChangedEntry() throws {
        let a = try add("09:00", "10:00"), b = try add("10:00", "11:00", "B")
        var edited = b; edited.projectId = q.id; try db.update(edited)
        XCTAssertThrowsError(try db.merge(a, with: b)) { XCTAssertEqual($0 as? EntryError, .changed) }
        XCTAssertEqual(try times(), ["09:00–10:00 A", "10:00–11:00 B"])
    }
    func testUndoMergeBringsBothBack() throws {
        var a = try add("09:00", "10:00", "A", tags: ["x"]), b = try add("10:12", "11:00", "B", issue: 8, tags: ["z"])
        a.importedKey = "k1"; b.importedKey = "k2"; try db.update(a); try db.update(b); a = try stored(a); b = try stored(b)
        let merged = try db.merge(a, with: b)
        try db.undoMerge(of: a, and: b, merged: merged)
        let rows = try all()
        XCTAssertEqual(try times(), ["09:00–10:00 A", "10:12–11:00 B"])
        XCTAssertEqual(rows.map(\.tags), [["x"], ["z"]])
        XCTAssertEqual(rows.map(\.issueNumber), [nil, 8])
        XCTAssertNotEqual(rows[1].uuid, b.uuid, "a synced deletion wins over a later edit")
    }
}
