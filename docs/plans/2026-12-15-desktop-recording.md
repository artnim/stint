# Desktop Recording Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac app records which app and piece of work is in front, and a Calendar window (Today and Week) offers the time no entry covers, to book on a project and issue or to remove.

**Architecture:** `TimeCore` stores raw spans in a local-only table, parses addresses, git folders and Rider's settings into clues, and computes open blocks with a pure function whenever they are shown. The app layer looks at the front window every 5 seconds and feeds a small tested state machine. Booking creates a normal synced entry; there is no link between entry and recording, because the entry covers the time.

**Tech Stack:** Swift 5, SwiftUI, GRDB 7 (inside `TimeCore` only), AppKit, ApplicationServices (Accessibility), Apple Events, XcodeGen, XCTest. No new dependency.

**Spec:** `docs/specs/2026-12-15-desktop-recording-design.md` (adds R24–R31).

## Global Constraints

- Work on branch `desktop-recording`, never on `main`. No push, no tag, no version bump.
- `App/` never imports GRDB; all database access goes through `TimeCore`.
- `TimeCore` also builds for iOS and watchOS: no AppKit or ApplicationServices there.
- Never written to disk: window titles, full addresses, file paths, hosts of unlinked sites. No logging of them either.
- The new tables are never in `SyncTables.synced` and never reach the outbox. Writing a span never calls `AppState.refresh()` or `scheduleSync()`.
- No entry is created without a click.
- Values from the spec: look every 5 s; idle after 5 min; looks more than 60 s apart end the span; an open span is written at least every 30 s; bridge idle pauses up to 15 min; fold and hide under 5 min; a prompt counts for at most 20 min; keep the current month and the two before it.
- Every build, Debug included, syncs with Martin's production iCloud data. All checks by hand in Tasks 6–8 run with `STINT_TEST_DB` (Task 6, Step 1), never on the real database or a copy opened through Settings, and with the installed Stint quit.
- The switch is `UserDefaults` key `desktopRecordingEnabled`, default off.
- Minimum macOS 14.0.
- Existing tests keep passing (`cd TimeCore && swift test`, 186 at the start).
- App build check: `xcodegen generate && xcodebuild -scheme Stint -configuration Debug -derivedDataPath build build`, expected `** BUILD SUCCEEDED **`.
- Commit subjects follow the log's style, e.g. `Recording: store desktop spans`.

## Review Focus

1. × on the block that is being recorded right now: what comes after must still be recorded, not extend the removed row. Test: `testRecordingContinuesAfterOpenSpanWasRemoved`, Task 3.
2. `github.com` pages that are no repository (`/settings/tokens`, `/notifications`, `/orgs/x`) must not be stored as `settings/tokens`. Test: `testGitHubPagesThatAreNoRepo`, Task 2.
3. A git folder that cannot be read normally (detached HEAD, no `origin`, broken worktree file, deleted folder) gives a folder name, never a crash or a wrong repo. Test: `testGitFolderOddCases`, Task 2.
4. The clock jumps back (time sync, travel): a span never ends before it starts. Test: `testClockGoingBackwards`, Task 3.
5. A day with a daylight-saving change and a span over midnight: blocks split at local midnight, lengths stay real. Test: `testMidnightAndDaylightSaving`, Task 4.

## File Structure

| File | Responsibility |
|---|---|
| `TimeCore/Sources/TimeCore/Recording/DesktopSpan.swift` | Records `DesktopSpan`, `LinkedSite`, `Clue` |
| `TimeCore/Sources/TimeCore/Recording/RecordingQueries.swift` | Everything that reads or writes the two tables, and booking |
| `TimeCore/Sources/TimeCore/Recording/ClueParser.swift` | Address, git folder, Rider settings → `Clue` |
| `TimeCore/Sources/TimeCore/Recording/SpanRecorder.swift` | State machine from looks to stored spans |
| `TimeCore/Sources/TimeCore/Recording/BlockBuilder.swift` | Pure function from spans to open blocks |
| `App/Recording/FrontWindow.swift` | Accessibility and Apple Events, off the main thread |
| `App/Recording/DesktopRecorder.swift` | Timer, idle time, lock and sleep, permission state |
| `App/Calendar/CalendarView.swift` | Window, Today/Week switch, loading, undo |
| `App/Calendar/TodayView.swift`, `WeekView.swift`, `BookingForm.swift` | One view each |
| `App/Settings/RecordingSettingsTab.swift` | Switch, permissions, linked sites, removed recordings |

---

### Task 1: Check the untested cases (throwaway)

Needs Martin at the Mac for about five minutes. The code is not kept.

**Files:**
- Modify: `docs/specs/2026-12-15-desktop-recording-design.md` (the spike table)

- [ ] **Step 1:** In the session scratchpad, write a script that runs `NSAppleScript` on one dedicated serial `DispatchQueue` (not the main thread), each script wrapped in `with timeout of 3 seconds`, and prints for the front app: bundle id, whether an address came back, its host only if it is `github.com` or `localhost`, and the AppleScript error number.
- [ ] **Step 2:** With Martin, check and note the result of each:
  - Brave: normal window, private window (`mode of front window`).
  - Chrome: private window.
  - Safari: normal window, private window, start page (`missing value` expected).
  - The GitHub Chrome app in front while another Chrome window is open: is `front window` of `com.google.Chrome` the app's window? If not, is there exactly one window with an empty name?
  - Automation denied for one browser: error `-1743` expected, no hang.
- [ ] **Step 3:** Update the spike table. Decision rules: if the Chrome app's window cannot be told reliably, Chrome apps record only the app name. If a browser hangs despite the timeout, stop and tell Martin before Task 6.
- [ ] **Step 4:** Commit: `docs: desktop recording, results for the untested browsers`.

---

### Task 2: Clues and storage

**Files:**
- Create: `TimeCore/Sources/TimeCore/Recording/DesktopSpan.swift`, `RecordingQueries.swift`, `ClueParser.swift`
- Modify: `TimeCore/Sources/TimeCore/Database/AppDatabase.swift` (migration `v6-desktop-recording` after `v5-assigned-issues`)
- Test: `TimeCore/Tests/TimeCoreTests/ClueParserTests.swift`, `RecordingStoreTests.swift`

**Interfaces:**
- Consumes: `ActivityLog.repoFullName(fromRemote:)`, `windowStart(now:months:calendar:)`.
- Produces:

```swift
public enum Clue: Equatable, Hashable {
    case app                                                  // nothing but the app name
    case folder(String)
    case repo(String, number: Int?, branch: String?)          // "owner/name"
    case site(String)                                         // "localhost:5005" or a linked host
}
public struct DesktopSpan: Codable, Identifiable, Equatable, FetchableRecord, MutablePersistableRecord {
    public enum EndReason: String, Codable { case next, idle, stopped }
    public var id: Int64?
    public var startUTC: Date
    public var endUTC: Date
    public var app: String
    public var repo: String?; public var number: Int?; public var branch: String?
    public var site: String?; public var folder: String?
    public var endReason: EndReason
    public var removedAt: Date?
    public init(id: Int64? = nil, startUTC: Date, endUTC: Date, app: String, clue: Clue,
                endReason: EndReason = .next, removedAt: Date? = nil)
    public var clue: Clue { get }
}
public struct LinkedSite: Codable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public var site: String; public var projectId: Int64      // id == site
    /// "https://Staging.example.com/x" -> "staging.example.com"; keeps a port; nil when there is no host.
    public static func normalize(_ input: String) -> String?
}
public struct Removal: Identifiable, Equatable {              // one × ; id == removedAt
    public var removedAt: Date; public var startUTC: Date; public var endUTC: Date; public var label: String
}
public enum ClueParser {
    public static func clue(forAddress address: String, linkedSites: Set<String>) -> Clue
    public static func clue(forFile path: String) -> Clue     // a file or a folder
    /// Folder of the open Rider solution whose display name starts the window title.
    public static func riderFolder(windowTitle: String, recentSolutions: Data, home: String) -> String?
}
extension AppDatabase {
    public func insertSpan(_ span: inout DesktopSpan) throws
    /// false when the row is gone or removed; then nothing was written.
    public func updateSpan(id: Int64, endUTC: Date, endReason: DesktopSpan.EndReason) throws -> Bool
    public func spans(from: Date, to: Date) throws -> [DesktopSpan]             // overlapping, not removed, by start
    public func removeRecording(from: Date, to: Date, at now: Date = Date()) throws -> Date?   // the removal's id
    public func restoreRecording(removedAt: Date) throws
    public func removals() throws -> [Removal]                                  // newest first
    public func pruneSpans(now: Date, calendar: Calendar) throws
    public func linkedSites() throws -> [LinkedSite]
    public func linkSite(_ input: String, projectId: Int64) throws              // normalizes; throws RecordingError.invalidSite
    public func unlinkSite(_ site: String) throws
}
public enum RecordingError: Error, Equatable { case invalidSite(String), endNotAfterStart, overlaps(Entry) }
```

- [ ] **Step 1: Write the failing parser tests**

```swift
final class ClueParserTests: XCTestCase {
    private func address(_ s: String, _ linked: Set<String> = []) -> Clue { ClueParser.clue(forAddress: s, linkedSites: linked) }

    func testGitHubAddresses() {
        XCTAssertEqual(address("https://github.com/AltensoSCM/AltensoSCM/pull/2010/files"), .repo("AltensoSCM/AltensoSCM", number: 2010, branch: nil))
        XCTAssertEqual(address("https://github.com/a/b/issues/12#issuecomment-1"), .repo("a/b", number: 12, branch: nil))
        XCTAssertEqual(address("https://github.com/a/b/tree/main"), .repo("a/b", number: nil, branch: nil))
    }
    func testGitHubPagesThatAreNoRepo() {
        for path in ["", "/", "/notifications", "/settings/tokens", "/orgs/x/repositories", "/marketplace/y", "/search/z",
                     "/pulls/assigned", "/issues/assigned", "/users/x", "/sponsors/x", "/apps/x", "/login/oauth"] {
            XCTAssertEqual(address("https://github.com" + path), .app, path)
        }
    }
    func testLocalhostAndLinkedSites() {
        XCTAssertEqual(address("https://localhost:5005/Surveys/6057?x=1"), .site("localhost:5005"))
        XCTAssertEqual(address("http://localhost/x"), .site("localhost"))
        XCTAssertEqual(address("https://Staging.example.com/a", ["staging.example.com"]), .site("staging.example.com"))
        XCTAssertEqual(address("https://example.com:8443/a", ["example.com:8443"]), .site("example.com:8443"))
    }
    func testUnlinkedAddressLeavesOnlyTheApp() {
        for a in ["https://staging.example.com/a", "https://github.com.evil.org/a/b", "file:///etc/hosts", "about:blank", "", "not an address"] {
            XCTAssertEqual(address(a), .app, a)
        }
        XCTAssertEqual(address("https://sub.example.com", ["example.com"]), .app)
    }
    func testNormalizeSite() {
        XCTAssertEqual(LinkedSite.normalize(" https://Staging.example.com/x?y "), "staging.example.com")
        XCTAssertEqual(LinkedSite.normalize("localhost:5005"), "localhost:5005")
        XCTAssertNil(LinkedSite.normalize("   "))
    }
}
```

Add, in the same class, tests that build real folders with `FileManager` in a temporary directory (write the `.git` files by hand, no `git` process):

  - `testGitFolderInACheckout`: `.git/HEAD` = `ref: refs/heads/fix/1528-x`, `.git/config` with `[remote "origin"]` and `url = git@github.com:a/b.git`; a file two levels down gives `.repo("a/b", number: nil, branch: "fix/1528-x")`.
  - `testGitFolderInAWorktree`: `.git` is a file `gitdir: <main>/.git/worktrees/w`; that folder has its own `HEAD` (`ref: refs/heads/gh-issue-1841-y`) and `commondir` = `../..`; expect the main checkout's repo with the worktree's branch.
  - `testGitFolderOddCases`: detached HEAD gives `branch: nil`; no `origin`, a `gitlab.com` origin, a `gitdir:` that points nowhere, and no `.git` at all each give `.folder(<name>)` (the checkout's top folder, or without `.git` the file's parent folder); a path that does not exist gives `.folder` of its parent's name.
  - `testRiderFolder`: a fixture string with three `<entry key="$USER_HOME$/…/Altenso.SCM.slnx">` items holding `<RecentProjectMetaInfo displayName="Altenso.SCM" opened="true">` and `<option name="activationTimestamp" value="…"/>`: one not opened but newest, two opened with different timestamps. Title `Altenso.SCM – GlobalUsings.cs` gives the folder of the opened one activated last, with `$USER_HOME$` replaced. Title `Other – x.cs` gives nil. Broken XML gives nil.

- [ ] **Step 2: Run** `cd TimeCore && swift test --filter ClueParserTests`. Expected: FAIL, `cannot find 'ClueParser' in scope`.

- [ ] **Step 3: Implement `DesktopSpan.swift` and `ClueParser.swift`.**
  - Address: `URLComponents`; only `http` and `https`; host compared lowercased and exactly. GitHub needs two path components and a first component outside this list: `settings, notifications, orgs, marketplace, search, pulls, issues, users, sponsors, apps, login, explore, topics, trending, collections, features, enterprise, organizations, account, codespaces, new, stars, dashboard`. The number is component 4 when component 3 is `pull` or `issues`.
  - Linked sites match `host:port` first, then `host`.
  - Git: walk up to the first `.git`; read `HEAD`, `commondir` and `config` as text. Check that the origin's host is exactly `github.com` before using `ActivityLog.repoFullName`.
  - Rider: Foundation's `XMLParser`. The display name must be followed by the end of the title, ` –` or ` [`.

- [ ] **Step 4: Run** the same command. Expected: PASS.

- [ ] **Step 5: Write the failing store tests**

```swift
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
}
```

- [ ] **Step 6: Run** `swift test --filter RecordingStoreTests`. Expected: FAIL, missing members.

- [ ] **Step 7: Add the migration and the queries.** Tables `desktopSpan` (columns as the struct's properties, index on `startUTC`) and `linkedSite` (`site` text primary key, `projectId` referencing `project` with cascade). When `removeRecording` splits a row, the **last** part keeps the original `id` (Task 3 relies on this); the new parts are inserted with `endReason` `.next`. All parts of one removal get the same `removedAt`.

- [ ] **Step 8: Run** `swift test`. Expected: all PASS. If a migration test lists the migrations or tables, extend it.

- [ ] **Step 9: Commit** `Recording: clues and local storage for desktop spans`.

---

### Task 3: From looks to spans

**Files:**
- Create: `TimeCore/Sources/TimeCore/Recording/SpanRecorder.swift`
- Test: `TimeCore/Tests/TimeCoreTests/SpanRecorderTests.swift`

**Interfaces:**
- Consumes: `insertSpan`, `updateSpan`, `Clue`.
- Produces:

```swift
public final class SpanRecorder {
    public let db: AppDatabase
    public static let idleLimit: TimeInterval = 300
    public static let maxGap: TimeInterval = 60
    public static let writeEvery: TimeInterval = 30
    /// Marks the newest span as `.stopped`, so a pause before a quit or crash is never bridged.
    public init(db: AppDatabase) throws
    public func look(app: String, clue: Clue, idle: TimeInterval, at now: Date) throws
    /// Lock, sleep, user switch, switch turned off, quit.
    public func stop(at now: Date) throws
}
```

- [ ] **Step 1: Write the failing tests.** Helper: `looks(from:to:app:clue:)` calls `look` every 5 s with `idle: 0`. `rows()` returns all `DesktopSpan`s by start.

  - `testOneSpanWhileNothingChanges`: 10 min of Rider gives one row, 10 min long within 30 s before `stop` and exactly up to the last look after it, reason `.stopped`.
  - `testAChangeEndsTheSpanWhereTheNextBegins`: Rider 5 min, then Chrome 5 min: two rows, first `.next`, `rows[0].endUTC == rows[1].startUTC`.
  - `testSameAppWithAnotherClueIsAnotherSpan`: `localhost:5005` then `.repo("a/b", number: 7, branch: nil)` in Chrome: two rows.
  - `testIdleEndsAtTheLastInput`: look at 10:00 with idle 0, then every 5 s up to 10:05 with growing idle: one row ending 10:00, reason `.idle`; no row grows while idle goes on.
  - `testAfterIdleANewSpanBegins`: continue with idle 0 at 10:08: second row starts 10:08, first keeps `.idle`.
  - `testLockDuringIdleMarksStopped`: as above, but `stop` at 10:06: the first row's reason is `.stopped`.
  - `testGapBetweenLooks`: looks at 10:00–10:01, next look 10:05: the first row ends 10:01 with `.stopped`, a second starts 10:05.
  - `testGapDuringIdleMarksStopped`: idle pause from 10:00, looks stop at 10:06 and resume 10:09: the first row's reason is `.stopped`.
  - `testNewRecorderMarksTheLastSpanStopped`: an `.idle` row in the database; `SpanRecorder(db:)` turns it into `.stopped`.
  - `testRecordingContinuesAfterOpenSpanWasRemoved`: record 10:00–10:10, `db.removeRecording(from: 10:00, to: 10:10)`, record on to 10:20: the removed row ends at 10:10 at the latest, and a visible row covers at least 10:10:30–10:20.
  - `testClockGoingBackwards`: look at 10:00 and 10:01, then at 09:30: no row has `endUTC < startUTC`; a new row starts at 09:30.

- [ ] **Step 2: Run** `swift test --filter SpanRecorderTests`. Expected: FAIL, `cannot find 'SpanRecorder' in scope`.
- [ ] **Step 3: Implement.** Insert a row on the first look; write its end every 30 s and on every change. When `updateSpan` returns false, start a new row at the previous look.
- [ ] **Step 4: Run** `swift test`. Expected: all PASS.
- [ ] **Step 5: Commit** `Recording: turn looks at the front window into spans`.

---

### Task 4: Blocks

**Files:**
- Create: `TimeCore/Sources/TimeCore/Recording/BlockBuilder.swift`
- Test: `TimeCore/Tests/TimeCoreTests/BlockBuilderTests.swift`

**Interfaces:**
- Consumes: `DesktopSpan`, `Clue`, `LinkedSite`, `ActivityLine`, `Repo`, `IssueCache`, `Entry`, `NudgeRules.issueNumber(inBranch:)`.
- Produces:

```swift
public struct Block: Identifiable, Equatable {
    public var startUTC: Date, endUTC: Date
    public var projectId: Int64?
    public var repoId: Int64?
    public var issueNumber: Int?
    public var issueTitle: String?       // nil when the number is not in the cache
    public var app: String
    public var clue: String              // what to show: "a/b #7", "localhost:5005", a folder, or ""
    public var site: String?             // set for a site clue, for "Always use this project"
    public var id: Date { startUTC }
}
public struct BlockInput {               // public memberwise init
    public var spans: [DesktopSpan]; public var entries: [Entry]; public var projects: [Project]
    public var repos: [Repo]; public var issues: [IssueCache]; public var sites: [LinkedSite]
    public var prompts: [ActivityLine]; public var now: Date; public var calendar: Calendar
}
public enum BlockBuilder {
    public static let minimum: TimeInterval = 300
    public static let bridge: TimeInterval = 900
    public static let promptLifetime: TimeInterval = 1200
    public static let terminals: Set<String> = ["iTerm2", "Terminal"]
    public static func blocks(_ input: BlockInput) -> [Block]
}
```

- [ ] **Step 1: Write the failing tests.** Helper `span("09:00", "09:30", app, clue, reason)` on 2026-12-15 in `berlin`. Data: project P with repo `a/b` (issue 1845 "Approval", issue 1841 "BOM", PR 2010 "Surveys" in the cache), project Q with repo `c/d`, site `localhost:5005` → P. Each test asserts the list of `(start, end, projectId, issueNumber)`:

| Test | Spans and entries | Expected |
|---|---|---|
| `testRepoNumberAndBranch` | PR 2010 address 9:00–9:30; branch `gh-issue-1841-x` 9:30–10:00 | P #2010 "Surveys" 9:00–9:30; P #1841 9:30–10:00 |
| `testBranchNumberNotInCacheIsIgnored` | branch `chore/adr-0020` 9:00–9:30 | P, no issue |
| `testAddressNumberNotInCacheKeepsNumberWithoutTitle` | address number 999 | P #999, title nil |
| `testRepoMatchIgnoresCase` | clue `A/B` | P |
| `testUnknownAndDeleted` | untracked repo; a site whose project is deleted; `.app` | all without project; clue texts `x/y`, `localhost:5005`, "" |
| `testEntriesAreSubtracted` | span 9:00–12:00, entry 10:00–11:00 | 9:00–10:00 and 11:00–12:00 |
| `testRunningEntryCoversUntilNow` | span 9:00–12:00, running since 10:00, now 12:00 | 9:00–10:00 |
| `testEntryFromTheDayBefore` | span 0:00–2:00, entry 23:00–1:00 | 1:00–2:00 |
| `testSameWorkIsJoined` | P #1845 from Rider 9:00–9:20, from VS Code 9:20–9:40 | one block 9:00–9:40 |
| `testIdlePauseIsBridged` | same PR 9:00–9:20 `.idle`, 9:32–9:50 | one block 9:00–9:50 |
| `testPauseIsNotBridged` | three cases: gap 16 min; reason `.stopped`; another issue after the pause | two blocks each |
| `testPauseWithAnEntryInsideIsNotBridged` | `.idle` 9:00–9:20, 9:32–9:50, entry 9:24–9:28 | two blocks |
| `testAlternatingShortPiecesMakeOneBlock` | A 3 min, B 2 min, A 3 min, B 2 min from 9:00, A = P #1845, B = Q | one block P #1845 9:00–9:10 |
| `testShortInterruptionIsFolded` | #1845 9:00–9:30, Slack 9:30–9:33, #1845 9:33–10:00 | one block 9:00–10:00 |
| `testLonelyShortPieceIsHidden` | one span of 4 min 59 s; another of exactly 5 min, apart | only the second |
| `testTestingTakesTheIssueBefore` | #1845 9:00–9:30, `localhost:5005` 9:30–9:50, #1841 9:50–10:20 | #1845 9:00–9:50; #1841 9:50–10:20 |
| `testTestingTakesTheIssueAfter` | Q 9:00–9:30, `localhost:5005` 9:30–9:50, #1845 9:50–10:20 | Q; #1845 9:30–10:20 |
| `testTestingAloneHasNoIssue` | `localhost:5005` 9:00–9:30 | P, no issue, `site == "localhost:5005"` |
| `testTerminalIsCutAtPrompts` | iTerm2 9:00–10:00; prompts 9:10 in `a/b` on `gh-issue-1841-x`, 9:25 in `c/d` | no project 9:00–9:10; P #1841 9:10–9:25; Q 9:25–9:45; no project 9:45–10:00 |
| `testPromptBeforeTheSpanStillCounts` | prompt 8:55, iTerm2 9:00–9:30 | first block ends 9:15 |
| `testMidnightAndDaylightSaving` | one span 2026-10-24 23:00 to 2026-10-25 04:00 Berlin | two blocks split at local midnight, 1 h and 5 h |

  Plus `testBlocksNeverOverlap`: 300 spans from a fixed-seed generator (lengths 10 s to 20 min, 4 clues, all 3 reasons, 5 entries); assert the result is sorted, `blocks[i].endUTC <= blocks[i+1].startUTC`, and no block intersects an entry.

- [ ] **Step 2: Run** `swift test --filter BlockBuilderTests`. Expected: FAIL, `cannot find 'BlockBuilder' in scope`.

- [ ] **Step 3: Implement** in this order, on a private `Piece` (range, resolved target, end reason):
  1. Drop removed spans. Cut at local midnights, at entries (a running one ends at `now`; ignore empty ones), and, for terminals, at prompts and at prompt + 20 min. A part that does not reach its span's end gets reason `.next`.
  2. Resolve each part (spec R26). Two targets are the same when project, repo and issue match; without a project, when the clue matches. A site and a repo without an issue in the same project are the same target.
  3. `normalize`: join touching pieces with the same target; bridge across `.idle` up to 15 min if no entry lies in the gap. "Touching" means equal instants on the same local day.
  4. While a piece under 5 min touches another: give the shortest (first on a tie) the target of its longer touching neighbour (the earlier on a tie), then `normalize`.
  5. Left to right: a piece with a project but no issue takes repo and issue from the touching piece before it if that has the same project and an issue, otherwise from the one after. Then `normalize`.
  6. Drop pieces under 5 min. `app` and `clue` come from the longest original part of the block.

- [ ] **Step 4: Run** `swift test`. Expected: all PASS.
- [ ] **Step 5: Commit** `Recording: build open blocks from spans`.

---

### Task 5: Load and book

**Files:**
- Modify: `TimeCore/Sources/TimeCore/Recording/RecordingQueries.swift`
- Test: `TimeCore/Tests/TimeCoreTests/BookingTests.swift`

**Interfaces:**
- Consumes: `BlockBuilder.blocks`, `Database.syncInsert`.
- Produces:

```swift
public struct Booking: Equatable {       // public memberwise init
    public var startUTC: Date, endUTC: Date
    public var projectId: Int64?, repoId: Int64?
    public var issueNumber: Int?, issueTitle: String?
    public var description: String
}
extension Block { public var booking: Booking { get } }   // description "#7: Title", "#7: " without a title, "" without an issue
extension AppDatabase {
    /// Entries that overlap [from, to), running included, by start.
    public func entriesOverlapping(from: Date, to: Date, now: Date = Date()) throws -> [Entry]
    public func blocks(from: Date, to: Date, prompts: [ActivityLine], now: Date, calendar: Calendar) throws -> [Block]
    @discardableResult public func book(_ booking: Booking, at now: Date = Date()) throws -> Entry
}
```

- [ ] **Step 1: Write the failing tests**

  - `testBookWritesANormalSyncedEntry`: 9:00:40–9:30:50 gives an entry 9:00–9:30 with all fields, and the outbox grows by one `entry` row.
  - `testBookedTimeIsNoLongerOpenAndComesBackAfterDelete`: insert a span 9:00–10:00, `blocks` gives one, `book` it, `blocks` gives none, `db.delete(entry)`, `blocks` gives one again.
  - `testBookRefusesAnOverlap`: existing entry 9:20–9:40, booking 9:00–10:00 throws `RecordingError.overlaps` with that entry; the entry count is unchanged. Same for a running entry started 9:50.
  - `testBookNextToAnEntryThatKeepsSeconds`: existing entry ends 10:00:40; booking 10:00:40–10:30 and booking 10:00–10:30 both start at 10:01.
  - `testBookRefusesEndNotAfterStart`: 9:00:10–9:00:50 throws `.endNotAfterStart`.
  - `testDeletedEntriesDoNotBlock`: a deleted entry 9:00–10:00 does not refuse a booking.
  - `testBlocksUseClosedIssuesFromTheWholeCache`: an issue closed 60 days ago, branch with its number: the block has the issue.
  - `testBookingDescriptions`: the three forms named above.

- [ ] **Step 2: Run** `swift test --filter BookingTests`. Expected: FAIL, missing members.
- [ ] **Step 3: Implement.** Check and insert run in one `write`. Cut both ends to the minute; if an entry ends less than 60 s after the cut start, move the start one minute on; then check the overlap. `blocks` reads the whole `issueCache`.
- [ ] **Step 4: Run** `swift test`. Expected: all PASS.
- [ ] **Step 5: Commit** `Recording: book a block as an entry`.

---

### Task 6: Recorder in the app, with its settings

**Files:**
- Create: `App/Recording/FrontWindow.swift`, `App/Recording/DesktopRecorder.swift`, `App/Settings/RecordingSettingsTab.swift`
- Modify: `App/StintApp.swift` (start next to `NudgeController`; `applicationWillTerminate` calls `stop`), `App/Settings/SettingsView.swift` (tab), `App/AppState.swift`, `App/Stint.entitlements`, `App/Stint.release.entitlements`, `project.yml`

**Interfaces:**
- Consumes: `SpanRecorder`, `ClueParser`, `linkedSites`, `linkSite`, `unlinkSite`, `pruneSpans`.
- Produces:

```swift
@Observable @MainActor final class DesktopRecorder {
    static let enabledKey = "desktopRecordingEnabled"
    static let shared: DesktopRecorder
    static var isAvailable: Bool            // false in a sandboxed build (APP_SANDBOX_CONTAINER_ID is set)
    private(set) var accessibilityAllowed: Bool
    private(set) var browserAccess: [String: Bool]   // browser name -> allowed; only browsers already asked
    func start(state: AppState)
    func setEnabled(_ on: Bool)
    func stop()
}
enum FrontWindow {                          // call off the main thread only
    static func clue(bundleId: String, pid: pid_t, linkedSites: Set<String>) -> (clue: Clue, browserDenied: Bool)
}
// AppState
var recordingVersion: Int                   // bumped by remove, restore, link, unlink
func performLocal(_ block: () throws -> Void)   // like perform, without refresh() and scheduleSync()
```

- [ ] **Step 1: Test database, entitlement and text.** In `AppState.load()`, inside `#if DEBUG`: when the environment variable `STINT_TEST_DB` holds a path, return `AppState(db: try AppDatabase.open(at: <path>))` without calling `startSync()` and without touching the `databasePath` default. Start the app with `STINT_TEST_DB=<scratch path>/test.sqlite build/Build/Products/Debug/Stint.app/Contents/MacOS/Stint`; Settings must show `Sync: not started`. `AppState.shared` is set only in `startSync()`, so set it on this path too, or the recorder does not start. `Sync now` must do nothing here. Add `com.apple.security.automation.apple-events` = true to both Mac entitlement files. In `project.yml`, target `Stint`, add `NSAppleEventsUsageDescription: "Stint reads the address of the front browser tab to recognise pull requests and sites you linked to a project."`
- [ ] **Step 2: `FrontWindow`.** One serial queue owned by `DesktopRecorder`. Browsers by bundle id: `com.google.Chrome`, `com.brave.Browser`, `com.apple.Safari`, and prefix `com.google.Chrome.app.` asked through Chrome as decided in Task 1. A private window (`mode` = `incognito`) returns `.app` before the address is read. AppleScript error `-1743` sets `browserDenied`; every other error or an empty address returns `.app`. Editors: `com.microsoft.VSCode` through `AXDocument`; `com.jetbrains.rider` through the title and the newest `recentSolutions.xml` by modification date. `AXUIElementSetMessagingTimeout` 1 s.
- [ ] **Step 3: `DesktopRecorder`.** A 5 s timer; skip a look while the previous one has not returned. Without Accessibility nothing is recorded. Idle time is the smallest `CGEventSource.secondsSinceLastEventType(.combinedSessionState, …)` over key down, mouse moved, left and right mouse down, scroll wheel and left mouse dragged. `stop(at:)` on `NSWorkspace` `willSleep`, `screensDidSleep`, `sessionDidResignActive`, on the distributed notification `com.apple.screenIsLocked`, when switched off and on quit; looks pause until the matching wake, unlock or activate notification. When `state.db` is another object than the recorder's, stop and make a new `SpanRecorder`. Call `pruneSpans` at launch and when the local day changes.
- [ ] **Step 4: Settings tab "Recording"** (icon `record.circle`, shown only when `isAvailable`): the switch `Record which app and project I work in`; one line on what is stored: `Stored on this Mac only: app names, GitHub repositories, branches, folder names, localhost ports and the sites below. No titles, no other addresses.`; the Accessibility state with a button that opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`; a line per denied browser with the `Privacy_Automation` pane; linked sites with a project picker, add and remove. Turning the switch on shows the system's Accessibility prompt.
- [ ] **Step 5: Build** with the command from Global Constraints. Expected: `** BUILD SUCCEEDED **`. Run `cd TimeCore && swift test`. Expected: all PASS.
- [ ] **Step 6: Check by hand** in the Debug app with `STINT_TEST_DB`. The file starts empty, so first add a test project and the repos used below in Settings → Projects. Martin switches it on and grants the permissions. Use Rider, VS Code, a PR, localhost and an unlinked page for a minute each, lock once. Then run `sqlite3 <test database> "SELECT time(startUTC), time(endUTC), app, repo, number, branch, site, folder, endReason FROM desktopSpan"`. Expected: the right clue for each; only the app name for the unlinked page; `stopped` at the lock.
- [ ] **Step 7: Commit** `Recording: record the front window, with a settings tab`.

---

### Task 7: Calendar window with Today, booking and removing

**Files:**
- Create: `App/Calendar/CalendarView.swift`, `App/Calendar/TodayView.swift`, `App/Calendar/BookingForm.swift`
- Modify: `App/StintApp.swift` (`Window("Calendar", id: "calendar")`, default size 1100 × 720), `App/Popover/PopoverView.swift` (button `Calendar…` before `Entries…`), `App/AppState.swift`, `App/Settings/RecordingSettingsTab.swift` (removed recordings), `TimeCore/Sources/TimeCore/Database/PreviewData.swift` (three spans for previews)

**Interfaces:**
- Consumes: `blocks`, `entriesOverlapping`, `book`, `removeRecording`, `restoreRecording`, `removals`, `ActivityLog.read(at:maxBytes:)`.
- Produces:

```swift
// AppState
func calendarData(from: Date, to: Date) -> (entries: [Entry], blocks: [Block])   // reads the prompt log with maxBytes 4_194_304
func book(_ booking: Booking) -> Entry?                                          // nil: lastError holds the reason
struct BookingForm: View { init(block: Block, onBook: @escaping (Booking) -> Void, onRemove: @escaping () -> Void) }
// CalendarView passes these to TodayView and WeekView
struct CalendarActions { var book: (Booking) -> Void; var remove: (Block) -> Void; var select: (Block?) -> Void }
```

- [ ] **Step 1: `AppState`.** `book` uses `perform`. Texts for `lastError`: overlap `That time overlaps "<description>" (10:00–11:00).`, end `End must be after start.`
- [ ] **Step 2: `CalendarView`.** Segmented `Today | Week`, opens on Today; until Task 8 only Today is shown. Reloads on `state.dataVersion`, on `state.recordingVersion` and every 30 s while visible. After a booking or ×, a line `Booked on <project>` or `Recording removed` with `Undo` for 6 s: undo deletes the entry or restores the removal. `state.lastError` is shown as in `EntriesView`. When recording is off and there is nothing recorded, show `Desktop recording is off.` with a link to Settings.
- [ ] **Step 3: `TodayView`.** Booked entries and blocks by time, with totals `booked` and `open`. Per block: times, app, project and issue or `No project`, the clue, length, then `Book` (project and issue title known: books at once; otherwise opens the form), `Assign` instead when there is no project, `Edit`, and × with the accessibility label `Remove recording`. A running entry shows `running`.
- [ ] **Step 4: `BookingForm`.** From and To (hour and minute), project picker, issue search over `state.allIssueRows` (choosing one sets project, repo, number, title and description), description (focused when empty), `Always use this project for <site>` for a block with `site` starting with `localhost` and no linked project, `Book`, `Remove`. `Book` needs a project. Changing the project to one that does not own the chosen repo clears repo and issue.
- [ ] **Step 5: Removed recordings** in the Recording tab: `state.db.removals()`, one line each with day, times, label and `Restore`. Empty: `Nothing removed.`
- [ ] **Step 6: Build and test** as in Task 6, Step 5.
- [ ] **Step 7: Check by hand** with `STINT_TEST_DB`: book at once, book through the form, refuse an overlap, undo both, × and restore, start a timer and see its time leave the open list. Take a screenshot for Martin.
- [ ] **Step 8: Commit** `Calendar: today view with booking and removing`.

---

### Task 8: Week view

**Files:**
- Create: `App/Calendar/WeekView.swift`
- Modify: `App/Calendar/CalendarView.swift`

**Interfaces:**
- Consumes: `calendarData`, `CalendarActions`, `BookingForm`.

- [ ] **Step 1: `WeekView`, layout B.** One column per day, week starting Monday, Saturday and Sunday only when they contain an entry or a block. A scrolling 0–24 h grid that opens at the hour before the earliest item, at the latest at 8:00. Entries solid, blocks dashed with ×, the project's colour from a fixed palette by `project.id`, grey without a project; text always in the label colour. Entries that overlap share the column's width. Day header: date, `4:30 booked`, `2:03 open`. An item that crosses midnight is drawn in both days.
- [ ] **Step 2: Navigation and side panel.** Previous and next week, `This week`, `Week 50, 7–13 December`, week totals. The panel shows `BookingForm` for a selected block. For a selected entry: its details read-only, and under `Recorded during this time` app and clue with minutes from `db.spans`, largest first.
- [ ] **Step 3: Build and test** as in Task 6, Step 5.
- [ ] **Step 4: Check by hand** with `STINT_TEST_DB`: a week with overlapping entries, a weekend entry, an entry over midnight, light and dark mode. Take a screenshot for Martin.
- [ ] **Step 5: Commit** `Calendar: week view`.

---

### Task 9: Documentation and final check

**Files:**
- Modify: `README.md` (feature line, a section "Desktop recording", the calendar), `docs/design.md` (remove idle detection from out of scope; the two local tables)

- [ ] **Step 1: README.** What is recorded and what never is, both permissions, linking staging and that it does not work backwards, the 5 and 15 minute rules in one sentence each, keeping for the current month plus two, that copies of the database contain recordings, Mac only, off by default.
- [ ] **Step 2: Spec by-hand list** (section 5): Chrome, the GitHub Chrome app, Brave, Safari, a private window, VS Code, Rider in a worktree, lock and sleep, a denied permission. Note each result in the commit body.
- [ ] **Step 3: Release build.** Build the Release configuration without running `scripts/release.sh` (no notarization, no upload). This build opens the real database, adds the two tables and syncs, so ask Martin first and copy `stint.sqlite` to a safe place. Start it and confirm that the browser prompt appears and an address is recognised under the hardened runtime.
- [ ] **Step 4: Run** `cd TimeCore && swift test` and the app build, plus `xcodebuild -scheme StintMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath build build`, because `TimeCore` changed. Expected: all PASS and `** BUILD SUCCEEDED **` twice.
- [ ] **Step 5: Commit** `docs: desktop recording and the calendar`.
