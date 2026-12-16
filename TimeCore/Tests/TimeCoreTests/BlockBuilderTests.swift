import XCTest
@testable import TimeCore

final class BlockBuilderTests: XCTestCase {
    private let p: Int64 = 1, q: Int64 = 2, deleted: Int64 = 3
    private let ab: Int64 = 11, cd: Int64 = 12
    private var now = local("2026-12-15 23:00")

    /// "09:00", "09:00:30" on 2026-12-15, or a full date.
    private func at(_ time: String) -> Date { local(time.count > 8 ? time : "2026-12-15 \(time)") }
    private func span(_ from: String, _ to: String, _ app: String = "Rider", _ clue: Clue = .app,
                      _ reason: DesktopSpan.EndReason = .next) -> DesktopSpan {
        DesktopSpan(startUTC: at(from), endUTC: at(to), app: app, clue: clue, endReason: reason)
    }
    private func entry(_ from: String, _ to: String?) -> Entry {
        Entry(projectId: p, description: "booked", startUTC: at(from), endUTC: to.map(at))
    }
    private func blocks(_ spans: [DesktopSpan], entries: [Entry] = [], prompts: [ActivityLine] = []) -> [Block] {
        func issue(_ number: Int, _ title: String, pr: Bool = false) -> IssueCache {
            IssueCache(repoId: ab, number: number, title: title, isPullRequest: pr, state: "open", updatedAt: at("08:00"))
        }
        return BlockBuilder.blocks(BlockInput(
            spans: spans, entries: entries,
            projects: [Project(id: p, clientId: nil, name: "P"), Project(id: q, clientId: nil, name: "Q"),
                       Project(id: deleted, clientId: nil, name: "Old", deletedAt: at("08:00"))],
            repos: [Repo(id: ab, projectId: p, owner: "a", name: "b"), Repo(id: cd, projectId: q, owner: "c", name: "d")],
            issues: [issue(1845, "Approval"), issue(1841, "BOM"), issue(2010, "Surveys", pr: true)],
            sites: [LinkedSite(site: "localhost:5005", projectId: p), LinkedSite(site: "old.example.com", projectId: deleted)],
            prompts: prompts, now: now, calendar: berlin))
    }
    private func pr(_ number: Int) -> Clue { .repo("a/b", number: number, branch: nil) }
    private func branch(_ name: String, in repo: String = "a/b") -> Clue { .repo(repo, number: nil, branch: name) }
    private func prompt(_ time: String, _ repo: String, _ branch: String = "main") -> ActivityLine {
        ActivityLine(date: at(time), cwd: "/x", branch: branch, repoFullName: repo)
    }
    private let localhost = Clue.site("localhost:5005")
    private let qWork = Clue.repo("c/d", number: nil, branch: "main")

    /// "09:00–09:30 p1 #2010"
    private func check(_ blocks: [Block], _ expected: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(blocks.map { b in
            "\(hhmm(b.startUTC))–\(hhmm(b.endUTC)) " + (b.projectId.map { $0 == p ? "P" : "Q" } ?? "none")
                + (b.issueNumber.map { " #\($0)" } ?? "")
        }, expected, file: file, line: line)
    }

    // MARK: from clue to project and issue

    func testRepoNumberAndBranch() {
        let result = blocks([span("09:00", "09:30", "Chrome", pr(2010)), span("09:30", "10:00", "Rider", branch("gh-issue-1841-x"))])
        check(result, ["09:00–09:30 P #2010", "09:30–10:00 P #1841"])
        XCTAssertEqual(result.map(\.issueTitle), ["Surveys", "BOM"])
        XCTAssertEqual(result.map(\.repoId), [ab, ab])
        XCTAssertEqual(result.map(\.app), ["Chrome", "Rider"])
        XCTAssertEqual(result.map(\.clue), ["a/b #2010", "a/b"])
    }
    func testBranchNumberNotInCacheIsIgnored() {
        check(blocks([span("09:00", "09:30", "Rider", branch("chore/adr-0020"))]), ["09:00–09:30 P"])
    }
    func testAddressNumberNotInCacheKeepsNumberWithoutTitle() {
        let result = blocks([span("09:00", "09:30", "Chrome", pr(999))])
        check(result, ["09:00–09:30 P #999"])
        XCTAssertNil(result[0].issueTitle)
    }
    func testRepoMatchIgnoresCase() {
        check(blocks([span("09:00", "09:30", "Rider", .repo("A/B", number: nil, branch: nil))]), ["09:00–09:30 P"])
    }
    func testUnknownAndDeleted() {
        let result = blocks([span("09:00", "09:30", "Rider", branch("x", in: "x/y")), span("09:30", "10:00", "Chrome", .site("old.example.com")),
                             span("10:00", "10:30", "Slack"), span("10:30", "11:00", "Mail")])
        check(result, ["09:00–09:30 none", "09:30–10:00 none", "10:00–10:30 none", "10:30–11:00 none"])
        XCTAssertEqual(result.map(\.clue), ["x/y", "old.example.com", "", ""])
        XCTAssertEqual(result.map(\.site), [nil, "old.example.com", nil, nil])
    }

    // MARK: entries

    func testEntriesAreSubtracted() {
        check(blocks([span("09:00", "12:00")], entries: [entry("10:00", "11:00")]), ["09:00–10:00 none", "11:00–12:00 none"])
    }
    func testRunningEntryCoversUntilNow() {
        now = at("12:00")
        check(blocks([span("09:00", "12:00")], entries: [entry("10:00", nil)]), ["09:00–10:00 none"])
    }
    func testEntryFromTheDayBefore() {
        check(blocks([span("00:00", "02:00")], entries: [entry("2026-12-14 23:00", "01:00")]), ["01:00–02:00 none"])
    }
    func testDeletedEntryCoversNothing() {
        var gone = entry("09:00", "12:00"); gone.deletedAt = at("12:30")
        check(blocks([span("09:00", "12:00")], entries: [gone]), ["09:00–12:00 none"])
    }

    // MARK: joining and pauses

    func testSameWorkIsJoined() {
        check(blocks([span("09:00", "09:20", "Rider", pr(1845)), span("09:20", "09:40", "Code", pr(1845))]), ["09:00–09:40 P #1845"])
    }
    func testIdlePauseIsBridged() {
        check(blocks([span("09:00", "09:20", "Chrome", pr(2010), .idle), span("09:32", "09:50", "Chrome", pr(2010))]), ["09:00–09:50 P #2010"])
    }
    func testPauseIsNotBridged() {
        let after = span("09:36", "09:50", "Chrome", pr(2010))
        check(blocks([span("09:00", "09:20", "Chrome", pr(2010), .idle), after]), ["09:00–09:20 P #2010", "09:36–09:50 P #2010"])
        check(blocks([span("09:00", "09:30", "Chrome", pr(2010), .stopped), after]), ["09:00–09:30 P #2010", "09:36–09:50 P #2010"])
        check(blocks([span("09:00", "09:30", "Chrome", pr(1845), .idle), after]), ["09:00–09:30 P #1845", "09:36–09:50 P #2010"])
    }
    func testPauseWithAnEntryInsideIsNotBridged() {
        check(blocks([span("09:00", "09:20", "Chrome", pr(2010), .idle), span("09:32", "09:50", "Chrome", pr(2010))],
                     entries: [entry("09:24", "09:28")]), ["09:00–09:20 P #2010", "09:32–09:50 P #2010"])
    }
    func testPauseWithARemovedRecordingInsideIsNotBridged() {
        var removed = span("09:24", "09:28", "Slack"); removed.removedAt = at("10:00")
        check(blocks([span("09:00", "09:20", "Chrome", pr(2010), .idle), removed, span("09:32", "09:50", "Chrome", pr(2010))]),
              ["09:00–09:20 P #2010", "09:32–09:50 P #2010"])
    }

    /// Looked at once before a pause and never again: the pause belongs to nothing.
    func testAGlanceBeforeAPauseBridgesNothingElse() {
        check(blocks([span("09:00", "09:20", "Rider", pr(1845)), span("09:20", "09:20", "Chrome", pr(2010), .idle), span("09:30", "09:50", "Rider", pr(1845))]),
              ["09:00–09:20 P #1845", "09:30–09:50 P #1845"])
    }

    // MARK: short pieces

    func testAlternatingShortPiecesMakeOneBlock() {
        check(blocks([span("09:00", "09:03", "Chrome", pr(1845)), span("09:03", "09:05", "Rider", qWork),
                      span("09:05", "09:08", "Chrome", pr(1845)), span("09:08", "09:10", "Rider", qWork)]), ["09:00–09:10 P #1845"])
    }
    func testShortInterruptionIsFolded() {
        check(blocks([span("09:00", "09:30", "Rider", pr(1845)), span("09:30", "09:33", "Slack"), span("09:33", "10:00", "Rider", pr(1845))]),
              ["09:00–10:00 P #1845"])
    }
    func testFoldedPieceDoesNotNameTheBlock() {
        let result = blocks([span("09:00", "09:03", "Rider", pr(1845)), span("09:03", "09:05", "Code", pr(1845)), span("09:05", "09:09", "Slack")])
        check(result, ["09:00–09:09 P #1845"])
        XCTAssertEqual(result[0].app, "Rider")
    }
    func testLonelyShortPieceIsHidden() {
        check(blocks([span("09:00", "09:04:59"), span("10:00", "10:05")]), ["10:00–10:05 none"])
    }

    // MARK: testing time

    func testTestingTakesTheIssueBefore() {
        check(blocks([span("09:00", "09:30", "Rider", pr(1845)), span("09:30", "09:50", "Chrome", localhost), span("09:50", "10:20", "Rider", pr(1841))]),
              ["09:00–09:50 P #1845", "09:50–10:20 P #1841"])
    }
    func testTestingTakesTheIssueAfter() {
        check(blocks([span("09:00", "09:30", "Rider", qWork), span("09:30", "09:50", "Chrome", localhost), span("09:50", "10:20", "Rider", pr(1845))]),
              ["09:00–09:30 Q", "09:30–10:20 P #1845"])
    }
    func testTestingAloneHasNoIssue() {
        let result = blocks([span("09:00", "09:30", "Chrome", localhost)])
        check(result, ["09:00–09:30 P"])
        XCTAssertEqual(result[0].site, "localhost:5005")
    }

    // MARK: terminal

    func testTerminalIsCutAtPrompts() {
        check(blocks([span("09:00", "10:00", "iTerm2")], prompts: [prompt("09:10", "a/b", "gh-issue-1841-x"), prompt("09:25", "c/d")]),
              ["09:00–09:10 none", "09:10–09:25 P #1841", "09:25–09:45 Q", "09:45–10:00 none"])
    }
    func testPromptBeforeTheSpanStillCounts() {
        check(blocks([span("09:00", "09:30", "iTerm2")], prompts: [prompt("08:55", "a/b")]), ["09:00–09:15 P", "09:15–09:30 none"])
    }
    func testPromptsOnlyCountInTerminals() {
        check(blocks([span("09:00", "09:30", "Slack")], prompts: [prompt("09:00", "a/b")]), ["09:00–09:30 none"])
    }

    // MARK: time

    func testMidnightAndDaylightSaving() {
        let result = blocks([span("2026-10-24 23:00", "2026-10-25 04:00", "Rider", pr(1845))])
        check(result, ["23:00–00:00 P #1845", "00:00–04:00 P #1845"])
        XCTAssertEqual(result.map { $0.endUTC.timeIntervalSince($0.startUTC) }, [3600, 5.0 * 3600])
    }
    func testOverlappingSpansCountOnce() {   // the clock was set back
        check(blocks([span("09:00", "10:00", "Slack"), span("09:30", "10:30", "Rider", pr(1845))]), ["09:00–10:00 none", "10:00–10:30 P #1845"])
    }
    func testBlocksNeverOverlap() {
        var seed: UInt64 = 42
        func random(_ n: Int) -> Int {   // linear congruential generator, the same numbers every run
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        let clues: [Clue] = [.app, pr(1845), localhost, qWork], reasons: [DesktopSpan.EndReason] = [.next, .idle, .stopped]
        var spans: [DesktopSpan] = [], t = at("2026-12-14 06:00")
        for _ in 0..<300 {
            let reason = reasons[random(3)], end = t + Double(10 + random(1190))
            spans.append(DesktopSpan(startUTC: t, endUTC: end, app: "X", clue: clues[random(4)], endReason: reason))
            t = reason == .next ? end : end + Double(random(1800))
        }
        now = t
        let entries = (0..<5).map { i -> Entry in
            let start = at("2026-12-14 08:00") + Double(i * 5 * 3600 + random(3600))
            return Entry(projectId: p, description: "", startUTC: start, endUTC: start + Double(600 + random(7200)))
        }
        let result = blocks(spans, entries: entries)
        XCTAssertGreaterThan(result.count, 20)
        for (a, b) in zip(result, result.dropFirst()) { XCTAssertLessThanOrEqual(a.endUTC, b.startUTC) }
        for b in result {
            XCTAssertGreaterThanOrEqual(b.endUTC.timeIntervalSince(b.startUTC), 300)
            XCTAssertFalse(entries.contains { $0.startUTC < b.endUTC && $0.endUTC! > b.startUTC })
        }
    }
    func testAWeekOfShortSpansIsFast() {
        let clues: [Clue] = [.app, pr(1845), localhost, qWork]
        let monday = at("2026-12-07 08:00")
        let spans = (0..<5000).map { (i: Int) -> DesktopSpan in
            let from = monday + Double(i * 30)
            return DesktopSpan(startUTC: from, endUTC: from + 30, app: "X", clue: clues[i * 7 % 4])
        }
        let start = Date()
        XCTAssertFalse(blocks(spans).isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
