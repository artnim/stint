import XCTest
@testable import TimeCore

private let base = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!
private func t(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

final class NudgeApplyTests: XCTestCase {
    var db: AppDatabase!
    var repo: Repo!
    var issue1766: IssueCache!

    override func setUpWithError() throws {
        db = try AppDatabase.inMemory()
        var p = Project(clientId: nil, name: "P")
        try db.write { try p.insert($0) }
        let r = try db.addRepo(fullName: "artnim/AltensoSCM")
        try db.assignRepo(r.id!, toProject: p.id)
        repo = try db.write { try Repo.fetchOne($0, key: r.id!)! }
        issue1766 = IssueCache(id: 1, repoId: repo.id!, number: 1766, title: "Timeline", isPullRequest: false, state: "open", updatedAt: base)
    }

    func testStartBackdatedKeepsModifiedAtNow() throws {
        let e = try db.start(description: "x", projectId: nil, at: t(30), startUTC: t(10))
        XCTAssertEqual(e.startUTC, t(10)); XCTAssertEqual(e.modifiedAt, t(30))
    }
    func testLatestEndUTC() throws {
        XCTAssertNil(try db.latestEndUTC())
        try db.start(description: "a", projectId: nil, at: t(0)); try db.stopRunning(at: t(20))
        try db.start(description: "b", projectId: nil, at: t(30))          // running: no end
        XCTAssertEqual(try db.latestEndUTC(), t(20))
    }
    func testApplyNoTimerStartsTheIssueBackdated() throws {
        XCTAssertTrue(try db.apply(.noTimer(repo: repo, branch: "feature/gh-issue-1766-x", issue: issue1766, startAt: t(0)), at: t(12)))
        let r = try XCTUnwrap(db.runningEntry())
        XCTAssertEqual(r.startUTC, t(0)); XCTAssertEqual(r.description, "#1766: Timeline")
        XCTAssertEqual(r.issueNumber, 1766); XCTAssertEqual(r.issueTitle, "Timeline")
        XCTAssertEqual(r.repoId, repo.id); XCTAssertEqual(r.projectId, repo.projectId)
    }
    func testApplyNoTimerWithoutIssueUsesTheBranchAsDescription() throws {
        try db.apply(.noTimer(repo: repo, branch: "fix/1528-x", issue: nil, startAt: t(0)), at: t(12))
        let r = try XCTUnwrap(db.runningEntry())
        XCTAssertEqual(r.description, "fix/1528-x"); XCTAssertNil(r.issueNumber); XCTAssertEqual(r.projectId, repo.projectId)
    }
    func testApplyNoTimerClampsToAnEntryFinishedMeanwhile() throws {
        try db.start(description: "a", projectId: nil, at: t(2)); try db.stopRunning(at: t(8))
        try db.apply(.noTimer(repo: repo, branch: "main", issue: nil, startAt: t(0)), at: t(12))
        XCTAssertEqual(try db.runningEntry()?.startUTC, t(8))
    }
    func testApplyNoTimerDoesNothingWhenATimerRuns() throws {
        let other = try db.start(description: "other", projectId: nil, at: t(5))
        XCTAssertFalse(try db.apply(.noTimer(repo: repo, branch: "main", issue: nil, startAt: t(0)), at: t(12)))
        XCTAssertEqual(try db.runningEntry()?.uuid, other.uuid)
        XCTAssertNil(try db.runningEntry()?.endUTC)
    }
    func testApplyWrongProjectStopsAtTheGivenTime() throws {
        let r = try db.start(description: "x", projectId: repo.projectId, at: t(0))
        XCTAssertTrue(try db.apply(.wrongProject(running: r, repoFullName: "artnim/artnimio", stopAt: t(20)), at: t(45)))
        XCTAssertNil(try db.runningEntry()); XCTAssertEqual(try db.latestEndUTC(), t(20))
    }
    func testApplyWrongProjectDoesNothingForAnotherEntry() throws {
        let old = try db.start(description: "x", projectId: repo.projectId, at: t(0))
        let new = try db.start(description: "y", projectId: repo.projectId, at: t(10))   // stops `old`, starts another
        XCTAssertFalse(try db.apply(.wrongProject(running: old, repoFullName: "artnim/artnimio", stopAt: t(20)), at: t(45)))
        XCTAssertEqual(try db.runningEntry()?.uuid, new.uuid)
        XCTAssertNil(try db.runningEntry()?.endUTC)
    }
    func testApplyWrongProjectDoesNothingWhenStopIsNotAfterStart() throws {
        let r = try db.start(description: "x", projectId: repo.projectId, at: t(20))
        XCTAssertFalse(try db.apply(.wrongProject(running: r, repoFullName: "artnim/artnimio", stopAt: t(20)), at: t(45)))
        XCTAssertEqual(try db.runningEntry()?.uuid, r.uuid)
    }
    func testApplyNoTimerCapsAFutureStartAtNow() throws {
        XCTAssertTrue(try db.apply(.noTimer(repo: repo, branch: "main", issue: nil, startAt: t(30)), at: t(12)))
        XCTAssertEqual(try db.runningEntry()?.startUTC, t(12))
    }
}
