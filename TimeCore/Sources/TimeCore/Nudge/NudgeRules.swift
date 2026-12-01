import Foundation

public enum Nudge: Equatable {
    case noTimer(repo: Repo, branch: String, issue: IssueCache?, startAt: Date)
    case wrongProject(running: Entry, repoFullName: String, stopAt: Date)

    /// Lowercased "owner/name"; the silence key.
    public var repoKey: String {
        switch self {
        case .noTimer(let repo, _, _, _): return repo.fullName.lowercased()
        case .wrongProject(_, let repoFullName, _): return repoFullName.lowercased()
        }
    }
}

public struct NudgeInput {
    public var activity: [ActivityLine]
    public var running: Entry?
    public var repos: [Repo]                  // tracked repos; deleted ones are ignored
    public var issues: [IssueCache]
    public var previousEnd: Date?             // end of the latest finished entry
    public var silencedUntil: [String: Date]  // repoKey -> end of silence
    public var now: Date

    public init(activity: [ActivityLine], running: Entry?, repos: [Repo], issues: [IssueCache],
                previousEnd: Date?, silencedUntil: [String: Date], now: Date) {
        self.activity = activity; self.running = running; self.repos = repos; self.issues = issues
        self.previousEnd = previousEnd; self.silencedUntil = silencedUntil; self.now = now
    }
}

public enum NudgeRules {
    public static let noTimerWindow: TimeInterval = 600
    public static let wrongProjectWindow: TimeInterval = 1200
    public static let runGap: TimeInterval = 1200
    public static let silence: TimeInterval = 3600
    public static let minPrompts = 2

    public static func evaluate(_ input: NudgeInput) -> Nudge? {
        let lines = input.activity.filter { $0.date <= input.now }.sorted { $0.date < $1.date }
        var tracked: [String: Repo] = [:]
        for repo in input.repos where repo.deletedAt == nil { tracked[repo.fullName.lowercased()] = repo }
        func silenced(_ key: String) -> Bool { (input.silencedUntil[key] ?? .distantPast) > input.now }

        guard let running = input.running else {
            return noTimer(input, lines, tracked, silenced)
        }
        guard let projectId = running.projectId else { return nil }
        return wrongProject(input, running, projectId, lines, tracked, silenced)
    }

    private static func noTimer(_ input: NudgeInput, _ lines: [ActivityLine], _ tracked: [String: Repo],
                                _ silenced: (String) -> Bool) -> Nudge? {
        let recent = lines.filter { $0.date > input.now.addingTimeInterval(-noTimerWindow) }
        let byKey = Dictionary(grouping: recent, by: \.repoKey)
        let candidates = byKey.filter { key, group in
            tracked[key]?.projectId != nil && group.count >= minPrompts && !silenced(key)
        }
        guard let (key, group) = candidates.max(by: { $0.value.last!.date < $1.value.last!.date }),
              let repo = tracked[key], let latest = group.last else { return nil }
        // the run may reach back beyond the window
        let all = lines.filter { $0.repoKey == key }
        var start = latest.date
        for older in all.reversed().drop(while: { $0.date > latest.date }) {
            guard start.timeIntervalSince(older.date) <= runGap else { break }
            start = older.date
        }
        if let previousEnd = input.previousEnd, previousEnd > start { start = previousEnd }
        let issue = issueNumber(inBranch: latest.branch).flatMap { number in
            input.issues.first { $0.repoId == repo.id && $0.number == number }
        }
        return .noTimer(repo: repo, branch: latest.branch, issue: issue, startAt: start)
    }

    private static func wrongProject(_ input: NudgeInput, _ running: Entry, _ projectId: Int64,
                                     _ lines: [ActivityLine], _ tracked: [String: Repo],
                                     _ silenced: (String) -> Bool) -> Nudge? {
        func isForeign(_ line: ActivityLine) -> Bool { tracked[line.repoKey]?.projectId != projectId }
        let sinceStart = lines.filter { $0.date > running.startUTC }
        let recent = sinceStart.filter { $0.date > input.now.addingTimeInterval(-wrongProjectWindow) }
        guard recent.count >= minPrompts, recent.allSatisfy(isForeign), let latest = recent.last,
              !silenced(latest.repoKey) else { return nil }
        var stop = latest.date
        for older in sinceStart.reversed().dropFirst() {
            guard stop.timeIntervalSince(older.date) <= runGap, isForeign(older) else { break }
            stop = older.date
        }
        return .wrongProject(running: running, repoFullName: latest.repoFullName, stopAt: stop)
    }

    /// The first 3-6 digit component of the branch name (components split at `/`, `-`, `_`).
    public static func issueNumber(inBranch branch: String) -> Int? {
        branch.split(whereSeparator: { "/-_".contains($0) })
            .first { (3...6).contains($0.count) && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
            .flatMap { Int($0) }
    }
}
