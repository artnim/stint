import XCTest
@testable import TimeCore

private let base = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!
private func t(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
private func line(_ minutes: Double, _ repo: String, branch: String = "main") -> ActivityLine {
    ActivityLine(date: t(minutes), cwd: "/w", branch: branch, repoFullName: repo)
}
private let scm = Repo(id: 1, projectId: 10, owner: "artnim", name: "AltensoSCM")
private let unmapped = Repo(id: 2, projectId: nil, owner: "artnim", name: "Papst")
private let issue1766 = IssueCache(id: 1, repoId: 1, number: 1766, title: "Timeline", isPullRequest: false, state: "open", updatedAt: base)
private func running(project: Int64?, startedAt minutes: Double) -> Entry {
    Entry(projectId: project, description: "x", startUTC: t(minutes))
}
private func input(_ activity: [ActivityLine], running: Entry? = nil, previousEnd: Date? = nil,
                   silenced: [String: Date] = [:], now: Double) -> NudgeInput {
    NudgeInput(activity: activity, running: running, repos: [scm, unmapped], issues: [issue1766],
               previousEnd: previousEnd, silencedUntil: silenced, now: t(now))
}

final class NudgeRulesTests: XCTestCase {
    func testIssueNumberInBranch() {
        XCTAssertEqual(NudgeRules.issueNumber(inBranch: "feature/gh-issue-1766-entity-timeline"), 1766)
        XCTAssertEqual(NudgeRules.issueNumber(inBranch: "1660-po-timeline-colors"), 1660)
        XCTAssertEqual(NudgeRules.issueNumber(inBranch: "fix/1528-material3-button-alignment"), 1528)
        XCTAssertEqual(NudgeRules.issueNumber(inBranch: "feature/issue-1736"), 1736)
        XCTAssertEqual(NudgeRules.issueNumber(inBranch: "chore/1480-dotnet-11"), 1480)
        XCTAssertNil(NudgeRules.issueNumber(inBranch: "hotfix/aspnetcore-10.0.14"))
        XCTAssertNil(NudgeRules.issueNumber(inBranch: "release/v1.9.1"))
        XCTAssertNil(NudgeRules.issueNumber(inBranch: "feature/remove-azure-function-quartz-9d32da"))
        XCTAssertNil(NudgeRules.issueNumber(inBranch: "feature/x-123456789"))
        XCTAssertNil(NudgeRules.issueNumber(inBranch: "main"))
    }

    func testNoTimerFiresWithIssueFromBranch() {
        let n = NudgeRules.evaluate(input([line(0, "artnim/altensoscm", branch: "feature/gh-issue-1766-x"),
                                           line(4, "Artnim/AltensoSCM", branch: "feature/gh-issue-1766-x")], now: 5))
        XCTAssertEqual(n, .noTimer(repo: scm, branch: "feature/gh-issue-1766-x", issue: issue1766, startAt: t(0)))
        XCTAssertEqual(n?.repoKey, "artnim/altensoscm")
    }

    func testNoTimerWithoutCachedIssueOffersProject() {
        let n = NudgeRules.evaluate(input([line(0, "artnim/AltensoSCM", branch: "fix/1528-x"), line(4, "artnim/AltensoSCM", branch: "fix/1528-x")], now: 5))
        XCTAssertEqual(n, .noTimer(repo: scm, branch: "fix/1528-x", issue: nil, startAt: t(0)))
    }

    func testNoTimerNeedsTwoPromptsInTenMinutes() {
        XCTAssertNil(NudgeRules.evaluate(input([line(4, "artnim/AltensoSCM")], now: 5)))
        XCTAssertNil(NudgeRules.evaluate(input([line(0, "artnim/AltensoSCM"), line(11, "artnim/AltensoSCM")], now: 12)))
    }

    func testNoTimerIgnoresUnmappedAndUntrackedRepos() {
        XCTAssertNil(NudgeRules.evaluate(input([line(0, "artnim/Papst"), line(1, "artnim/Papst")], now: 2)))
        XCTAssertNil(NudgeRules.evaluate(input([line(0, "artnim/artnimio"), line(1, "artnim/artnimio")], now: 2)))
    }

    func testNoTimerStartsAtFirstPromptOfTheRunClampedToPreviousEnd() {
        // run: 0, 15, 30, 34 (gaps <= 20 min); the prompt at -30 is a different run
        let lines = [line(-30, "artnim/AltensoSCM"), line(0, "artnim/AltensoSCM"), line(15, "artnim/AltensoSCM"),
                     line(30, "artnim/AltensoSCM"), line(34, "artnim/AltensoSCM")]
        guard case .noTimer(_, _, _, let startAt)? = NudgeRules.evaluate(input(lines, now: 35)) else { return XCTFail() }
        XCTAssertEqual(startAt, t(0))
        guard case .noTimer(_, _, _, let clamped)? = NudgeRules.evaluate(input(lines, previousEnd: t(10), now: 35)) else { return XCTFail() }
        XCTAssertEqual(clamped, t(10))
    }

    func testWrongProjectFiresForUntrackedRepo() {
        let r = running(project: 10, startedAt: -60)
        let n = NudgeRules.evaluate(input([line(-5, "artnim/AltensoSCM"), line(2, "artnim/artnimio"), line(18, "artnim/artnimio")], running: r, now: 20))
        XCTAssertEqual(n, .wrongProject(running: r, repoFullName: "artnim/artnimio", stopAt: t(2)))
    }

    func testWrongProjectSuppressedByOnePromptInTheTimersProject() {
        let r = running(project: 10, startedAt: -60)
        XCTAssertNil(NudgeRules.evaluate(input([line(2, "artnim/artnimio"), line(10, "artnim/AltensoSCM"), line(18, "artnim/artnimio")], running: r, now: 20)))
    }

    func testWrongProjectNeedsTwoPromptsAndAProject() {
        XCTAssertNil(NudgeRules.evaluate(input([line(18, "artnim/artnimio")], running: running(project: 10, startedAt: -60), now: 20)))
        XCTAssertNil(NudgeRules.evaluate(input([line(10, "artnim/artnimio"), line(18, "artnim/artnimio")], running: running(project: nil, startedAt: -60), now: 20)))
    }

    func testWrongProjectIgnoresPromptsBeforeTimerStart() {
        // timer started at minute 15 on purpose; only one foreign prompt since
        let r = running(project: 10, startedAt: 15)
        XCTAssertNil(NudgeRules.evaluate(input([line(5, "artnim/artnimio"), line(10, "artnim/artnimio"), line(18, "artnim/artnimio")], running: r, now: 20)))
    }

    func testSilencedRepoDoesNotNudge() {
        let lines = [line(0, "artnim/AltensoSCM"), line(4, "artnim/AltensoSCM")]
        XCTAssertNil(NudgeRules.evaluate(input(lines, silenced: ["artnim/altensoscm": t(30)], now: 5)))
        XCTAssertNotNil(NudgeRules.evaluate(input(lines, silenced: ["artnim/altensoscm": t(4)], now: 5)))
    }

    func testWrongProjectSilencedRepoDoesNotNudge() {
        let r = running(project: 10, startedAt: -60)
        let lines = [line(2, "artnim/artnimio"), line(18, "artnim/artnimio")]
        XCTAssertNil(NudgeRules.evaluate(input(lines, running: r, silenced: ["artnim/artnimio": t(30)], now: 20)))
        XCTAssertNotNil(NudgeRules.evaluate(input(lines, running: r, silenced: ["artnim/artnimio": t(19)], now: 20)))
    }

    func testEvaluateSortsAndIgnoresFutureLines() {
        let n = NudgeRules.evaluate(input([line(4, "artnim/AltensoSCM"), line(0, "artnim/AltensoSCM"), line(90, "artnim/AltensoSCM")], now: 5))
        guard case .noTimer(_, _, _, let startAt)? = n else { return XCTFail() }
        XCTAssertEqual(startAt, t(0))
        XCTAssertNil(NudgeRules.evaluate(input([line(50, "artnim/AltensoSCM"), line(60, "artnim/AltensoSCM")], now: 5)))
    }
}
