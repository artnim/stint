import AppKit
import Foundation
import Observation
import TimeCore

@Observable @MainActor
final class AppState {
    private(set) var db: AppDatabase
    var running: Entry?
    /// Bumped on every refresh(); lets views regenerate derived data (e.g. the report PDF).
    var dataVersion = 0
    /// Bumped when recordings are removed or restored or a site is linked: local changes that need no refresh() and no sync.
    private(set) var recordingVersion = 0
    var recents: [RecentItem] = []
    var projects: [Project] = []
    var clients: [Client] = []
    var repos: [Repo] = []
    var now = Date()
    var staleRunning: Entry?
    var lastError: String?
    var issueRows: [IssueRow] = []          // assigned to me (popover default)
    var allIssueRows: [IssueRow] = []       // every open issue of tracked repos + recently closed (popover search)

    /// Closed issues stay searchable for this long, so time can be booked on something just closed.
    static var closedSearchCutoff: Date { Date().addingTimeInterval(-30 * 86400) }
    var githubError: String?
    var pendingNudge: Nudge?

    private var ticker: Timer?

    static weak var shared: AppState?   // read only from @MainActor tasks

    var syncStatus = "Sync: not started"
    private var transport: CloudKitTransport?
    private var engine: SyncEngine?
    private var debouncedSync: Task<Void, Never>?
    private var periodicSync: Timer?

    func startSync() {
        Self.shared = self
        let transport = CloudKitTransport(database: db)
        self.transport = transport
        engine = SyncEngine(database: db, transport: transport)
        periodicSync = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncNow(reason: "periodic") }
        }
        NotificationCenter.default.addObserver(forName: CloudKitTransport.accountChangedNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.syncNow(reason: "account changed") }
        }
        Task { await syncNow(reason: "launch") }
    }

    func syncNow(reason: String) async {
        guard let transport, let engine else { return }
        let available = await transport.accountAvailable()
        guard !Task.isCancelled else { return }   // a superseded debounce must not report "not signed in"
        guard available else { syncStatus = "Sync off: not signed in to iCloud"; return }
        do {
            // R11: a different iCloud account keeps the local data and stops syncing
            let user = try await transport.userRecordName()
            if let stored = try db.setting("syncUserRecordID"), !stored.isEmpty {
                guard stored == user else { syncStatus = "iCloud account changed, sync stopped"; return }
            } else {
                try db.setSetting("syncUserRecordID", user)
            }
            try await transport.prepare()
            let s = try await engine.sync()
            refresh()
            let stamp = Date().formatted(date: .omitted, time: .shortened)
            syncStatus = "Synced \(stamp): \(s.pushed) up, \(s.pulled) down" + (s.deleted > 0 ? ", \(s.deleted) deleted" : "")
                + (s.failed > 0 ? ", \(s.failed) failed" : "")
        } catch {
            syncStatus = "Sync problem: \(error.localizedDescription)"
        }
    }

    /// Called after every local write: sync two seconds after the last one.
    func scheduleSync() {
        debouncedSync?.cancel()
        debouncedSync = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncNow(reason: "local change")
        }
    }

    static let defaultDatabaseURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Stint/stint.sqlite")

    static var databaseURL: URL {
        if let p = UserDefaults.standard.string(forKey: "databasePath"), !p.isEmpty {
            return URL(fileURLWithPath: p)
        }
        return defaultDatabaseURL
    }

    /// Debug builds only: a separate database that never syncs, for trying things out.
    private static var testDatabasePath: String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["STINT_TEST_DB"]
        #else
        return nil
        #endif
    }

    init(db: AppDatabase) {
        self.db = db
        refresh()
        if let r = running, r.startUTC < Date().addingTimeInterval(-12 * 3600) {
            staleRunning = r
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    /// Opens the configured database; on a migration failure shows the error and quits (spec §7).
    static func load() -> AppState {
        do {
            if let path = testDatabasePath {
                let state = AppState(db: try AppDatabase.open(at: URL(fileURLWithPath: path)))
                shared = state
                return state
            }
            let state = AppState(db: try AppDatabase.open(at: databaseURL))
            state.startSync()
            return state
        } catch {
            // load() runs while SwiftUI builds the scene graph, where a modal run loop aborts the app;
            // show the alert once the main run loop is up, on a throwaway in-memory database without sync.
            let path = databaseURL.path
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Stint cannot open its database"
                alert.informativeText = "\(path)\n\n\(error)"
                alert.runModal()
                NSApplication.shared.terminate(nil)
                exit(1)
            }
            return AppState(db: try! AppDatabase.inMemory())
        }
    }

    func reopen(at url: URL) throws {
        guard Self.testDatabasePath == nil else { throw CocoaError(.featureUnsupported) }   // would start syncing test data
        db = try AppDatabase.open(at: url)
        UserDefaults.standard.set(url.path, forKey: "databasePath")
        let transport = CloudKitTransport(database: db)
        self.transport = transport
        engine = SyncEngine(database: db, transport: transport)
        refresh()
        scheduleSync()
    }

    func refresh() {
        defer { dataVersion += 1 }
        do {
            running = try db.runningEntry()
            recents = try db.recents(limit: 10)
            projects = try db.allProjects()
            clients = try db.allClients()
            repos = try db.allRepos()
            issueRows = try db.openIssueRows()
            allIssueRows = try db.searchIssueRows(closedSince: Self.closedSearchCutoff)
        } catch {
            lastError = "\(error)"
        }
    }

    /// Fetches the issues assigned to you with every configured account, plus every open issue of
    /// each tracked repository (trying the accounts in order until one can read it), and merges
    /// them. Issues missing from the merged result are closed only when everything succeeded, so
    /// one failing token or unreadable repo never hides another organisation's issues.
    func syncIssues() async {
        let accounts = KeychainStore.githubAccounts().map { GitHubAccountCredential(label: $0.label, token: $0.token) }
        guard !accounts.isEmpty else { githubError = "No GitHub token. Add one in Settings → GitHub."; return }
        let outcome = await AccountSync.run(accounts: accounts, db: db, closedSince: Self.closedSearchCutoff)
        if outcome.applied {
            refresh()
            scheduleSync()   // the snapshot (R18) leaves soon; nothing to push when unchanged
        }
        githubError = outcome.rejectedLabels.isEmpty ? nil
            : "GitHub rejected the token for \(outcome.rejectedLabels.joined(separator: ", ")) (401). Check Settings → GitHub."
    }

    /// Tracks "owner/name" so its open issues are searchable before anything is assigned to you.
    func addRepo(fullName: String) {
        perform { try db.addRepo(fullName: fullName) }
        if lastError == nil { Task { await syncIssues() } }
    }

    func startIssue(_ row: IssueRow) {
        perform {
            try db.start(description: "#\(row.issue.number): \(row.issue.title)", projectId: row.repo.projectId,
                         repoId: row.repo.id, issueNumber: row.issue.number, issueTitle: row.issue.title)
        }
    }

    func assignRepo(_ repoId: Int64, to projectId: Int64?) {
        perform { try db.assignRepo(repoId, toProject: projectId) }
    }

    @discardableResult
    func createProject(named name: String, clientId: Int64?) -> Int64? {
        var p = Project(clientId: clientId, name: name)
        perform { try db.insert(&p) }
        return p.id
    }

    func createClient(named name: String) {
        var c = Client(name: name)
        perform { try db.insert(&c) }
    }

    func deleteClient(_ c: Client) {
        perform { try db.delete(c) }     // projects keep existing with clientId = NULL
    }

    func deleteProject(_ p: Project) {
        perform { try db.delete(p) }     // entries and repos keep existing with projectId = NULL
    }

    func updateProject(_ p: Project) {
        perform { try db.update(p) }
    }

    var userName: String {
        get { (try? db.setting("userName")) ?? "" }
        set { try? db.setSetting("userName", newValue); scheduleSync() }
    }

    func projectName(_ id: Int64?) -> String {
        projects.first { $0.id == id }?.name ?? ""
    }

    func elapsed(_ e: Entry) -> String {
        let s = Int(max(0, now.timeIntervalSince(e.startUTC)))
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    var menuTitle: String {
        let mark = pendingNudge == nil ? "" : "● "
        guard let r = running else { return mark }
        let tag = r.issueNumber.map { "#\($0)" } ?? projectName(r.projectId)
        return mark + (tag.isEmpty ? elapsed(r) : "\(elapsed(r)) \(tag)")
    }

    func start(_ item: RecentItem) {
        perform { try db.start(description: item.description, projectId: item.projectId, repoId: item.repoId,
                               issueNumber: item.issueNumber, issueTitle: item.issueTitle) }
    }

    func startNew(description: String, projectId: Int64?) {
        perform { try db.start(description: description, projectId: projectId) }
    }

    func stop() {
        perform { try db.stopRunning() }
    }

    func stopRunning(at date: Date) {
        perform { try db.stopRunning(at: date) }
        staleRunning = nil
    }

    func updateRunningDescription(_ text: String) {
        guard let current = running, current.description != text else { return }
        perform {
            guard var r = try db.runningEntry() else { return }   // never write a stale in-memory record
            r.description = text
            try db.update(r)
        }
    }

    func perform(_ block: () throws -> Void) {
        do { try block(); lastError = nil } catch { lastError = Self.text(for: error) }
        refresh()
        scheduleSync()
    }

    /// Like perform, for recordings and linked sites, which stay on this Mac.
    private func performLocal(_ block: () throws -> Void) {
        do { try block(); lastError = nil } catch { lastError = Self.text(for: error) }
        recordingVersion += 1
    }

    private static func text(for error: Error) -> String {
        switch error as? EntryError {
        case .splitOutside: return "The split time must be inside the entry."
        case .changed: return "Nothing was done: the entry was changed in the meantime."
        case nil: break
        }
        switch error as? RecordingError {
        case .invalidSite(let input): return "\"\(input)\" is not a site. Enter a host like staging.example.com."
        case .endNotAfterStart: return "End must be after start."
        case .overlaps(let entry):
            let from = entry.startUTC.formatted(date: .omitted, time: .shortened)
            let to = entry.endUTC?.formatted(date: .omitted, time: .shortened) ?? "running"
            return "That time overlaps \"\(entry.description)\" (\(from)–\(to))."
        case nil: return "\(error)"
        }
    }

    /// Entries and open blocks in [from, to).
    func calendarData(from: Date, to: Date) -> (entries: [Entry], blocks: [Block]) {
        let now = Date()
        // a day more than shown: a recording can begin the evening before
        let prompts = ActivityLog.read(at: NudgeController.defaultLogURL, maxBytes: 4_194_304, since: from - 86400)
        do {
            return (try db.entriesOverlapping(from: from, to: to, now: now),
                    try db.blocks(from: from, to: to, prompts: prompts, now: now, calendar: .current))
        } catch {
            lastError = Self.text(for: error)
            return ([], [])
        }
    }

    /// nil when the booking was refused; lastError says why.
    func book(_ booking: Booking) -> Entry? {
        var entry: Entry?
        perform { entry = try db.book(booking) }
        return entry
    }

    /// Returns both parts; nil when refused, lastError says why.
    func split(_ entry: Entry, second: Booking) -> (first: Entry, second: Entry)? {
        var parts: (first: Entry, second: Entry)?
        perform { parts = try db.split(entry, second: second) }
        return parts
    }

    func undoSplit(of entry: Entry, parts: (first: Entry, second: Entry)) {
        perform { try db.undoSplit(of: entry, parts: parts) }
    }

    func mergePartner(of entry: Entry) -> Entry? {
        (try? db.mergePartner(of: entry, calendar: .current)) ?? nil
    }

    /// Returns the merged entry; nil when refused, lastError says why.
    func merge(_ first: Entry, with second: Entry) -> Entry? {
        var merged: Entry?
        perform { merged = try db.merge(first, with: second) }
        return merged
    }

    func undoMerge(of first: Entry, and second: Entry, merged: Entry) {
        perform { try db.undoMerge(of: first, and: second, merged: merged) }
    }

    /// Returns the entry with its new times; nil when refused, lastError says why.
    func retime(_ entry: Entry, from start: Date, to end: Date) -> Entry? {
        var retimed: Entry?
        perform { retimed = try db.retime(entry, from: start, to: end) }
        return retimed
    }

    func undoRetime(of entry: Entry, retimed: Entry) {
        perform { try db.undoRetime(of: entry, retimed: retimed) }
    }

    /// Returns the removal's id for restoreRecording.
    func removeRecording(_ block: Block) -> Date? {
        var removal: Date?
        performLocal { removal = try db.removeRecording(from: block.startUTC, to: block.endUTC) }
        return removal
    }

    func restoreRecording(_ removedAt: Date) {
        performLocal { try db.restoreRecording(removedAt: removedAt) }
    }

    /// What was in front while `entry` ran, the longest first; nothing under a minute.
    func recorded(during entry: Entry) -> [(source: String, length: TimeInterval)] {
        let end = entry.endUTC ?? Date()
        var lengths: [String: TimeInterval] = [:]
        for span in (try? db.spans(from: entry.startUTC, to: end)) ?? [] {
            let text = span.clue.text
            lengths[text.isEmpty ? span.app : "\(span.app), \(text)", default: 0]
                += min(span.endUTC, end).timeIntervalSince(max(span.startUTC, entry.startUTC))
        }
        return lengths.filter { $0.value >= 60 }.map { (source: $0.key, length: $0.value) }.sorted { $0.length > $1.length }
    }

    func linkSite(_ site: String, to projectId: Int64) {
        performLocal { try db.linkSite(site, projectId: projectId) }
    }

    func unlinkSite(_ site: String) {
        performLocal { try db.unlinkSite(site) }
    }

    func entries(year: Int, month: Int) -> [Entry] {
        let (s, e) = monthRange(year: year, month: month, calendar: .current)
        return (try? db.entries(from: s, to: e)) ?? []
    }

    /// Returns false (and sets lastError) when end is not after start.
    @discardableResult
    func update(_ entry: Entry) -> Bool {
        if let end = entry.endUTC, end <= entry.startUTC {
            lastError = "End must be after start."
            return false
        }
        perform { try db.update(entry) }
        return lastError == nil
    }

    func delete(_ entry: Entry) {
        perform { try db.delete(entry) }
    }

    func addEntry(on day: Date) {
        let cal = Calendar.current
        let start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
        var e = Entry(description: "", startUTC: start, endUTC: start.addingTimeInterval(3600))
        perform { try db.insert(&e) }
    }
}
