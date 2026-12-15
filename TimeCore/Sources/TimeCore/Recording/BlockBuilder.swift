import Foundation

/// Recorded time that no entry covers, ready to be booked (R28). Computed when shown, never stored.
public struct Block: Identifiable, Equatable {
    public var startUTC: Date
    public var endUTC: Date
    public var projectId: Int64?
    public var repoId: Int64?
    public var issueNumber: Int?
    public var issueTitle: String?   // nil when the number is not in the cache
    public var app: String
    public var clue: String          // what to show: "a/b #7", "localhost:5005", a folder, or ""
    public var site: String?         // set for a site clue, for "Always use this project"
    public var id: Date { startUTC }
}

public struct BlockInput {
    public var spans: [DesktopSpan]      // removed ones only keep a pause from being bridged
    public var entries: [Entry]          // everything that overlaps the spans, the running entry included
    public var projects: [Project]
    public var repos: [Repo]
    public var issues: [IssueCache]
    public var sites: [LinkedSite]
    public var prompts: [ActivityLine]
    public var now: Date
    public var calendar: Calendar

    public init(spans: [DesktopSpan], entries: [Entry], projects: [Project], repos: [Repo], issues: [IssueCache],
                sites: [LinkedSite], prompts: [ActivityLine], now: Date, calendar: Calendar) {
        self.spans = spans; self.entries = entries; self.projects = projects; self.repos = repos; self.issues = issues
        self.sites = sites; self.prompts = prompts; self.now = now; self.calendar = calendar
    }
}

public enum BlockBuilder {
    public static let minimum: TimeInterval = 300
    public static let bridge: TimeInterval = 900
    public static let promptLifetime: TimeInterval = 1200
    public static let terminals: Set<String> = ["iTerm2", "Terminal"]

    public static func blocks(_ input: BlockInput) -> [Block] {
        let resolver = Resolver(input)
        let visible = input.spans.filter { $0.removedAt == nil }.sorted { $0.startUTC < $1.startUTC }
        let entries = input.entries.filter { $0.deletedAt == nil }
            .map { ($0.startUTC, $0.endUTC ?? input.now) }.filter { $0.0 < $0.1 }.sorted { $0.0 < $1.0 }
        let removed = input.spans.filter { $0.removedAt != nil }.map { ($0.startUTC, $0.endUTC) }
        let prompts = relevantPrompts(input, visible)

        var pieces: [Piece] = []
        var covered = Date.distantPast
        for span in visible {
            var ranges = subtract(entries, from: max(span.startUTC, covered), to: span.endUTC)
            if span.startUTC == span.endUTC, span.endReason == .idle, span.startUTC >= covered {
                ranges = [(span.startUTC, span.endUTC)]   // opened and then only read: no length yet, but the pause begins here
            }
            for (start, end) in ranges {
                let isTerminal = terminals.contains(span.app)
                let cuts = midnights(from: start, to: end, input.calendar)
                    + (isTerminal ? prompts.flatMap { [$0.date, $0.date + promptLifetime] } : [])
                let edges = [start] + Set(cuts).filter { $0 > start && $0 < end }.sorted() + [end]
                for (a, b) in zip(edges, edges.dropFirst()) {
                    var clue = span.clue
                    if isTerminal, let prompt = prompts.last(where: { $0.date <= a }), a < prompt.date + promptLifetime {
                        clue = .repo(prompt.repoFullName, number: nil, branch: prompt.branch)
                    }
                    let target = resolver.target(clue, app: span.app)
                    pieces.append(Piece(start: a, end: b, target: target, reason: b == span.endUTC ? span.endReason : .next,
                                        parts: [Part(length: b.timeIntervalSince(a), app: span.app, clue: clue, target: target)]))
                }
            }
            covered = max(covered, span.endUTC)
        }
        // nothing joins across midnight, so each day stands alone
        return Dictionary(grouping: pieces) { input.calendar.startOfDay(for: $0.start) }
            .sorted { $0.key < $1.key }
            .flatMap { day($0.value, blockers: entries + removed) }
    }

    // MARK: pieces

    /// What a piece is booked on. `key` tells pieces without a project apart.
    private struct Target {
        var projectId: Int64?
        var repoId: Int64?
        var issue: Int?
        var title: String?
        var key: String

        func isSameWork(as other: Target) -> Bool {
            guard projectId != nil else { return other.projectId == nil && key == other.key }
            return projectId == other.projectId && issue == other.issue && (issue == nil || repoId == other.repoId)
        }
    }
    private struct Part { var length: TimeInterval; var app: String; var clue: Clue; var target: Target }
    private struct Piece {
        var start: Date, end: Date
        var target: Target
        var reason: DesktopSpan.EndReason
        var parts: [Part]
        var length: TimeInterval { end.timeIntervalSince(start) }
    }

    private static func day(_ all: [Piece], blockers: [(Date, Date)]) -> [Block] {
        var pieces: [Piece] = []

        /// Joins piece `i` with the one after it when both are the same work and touch, or only a short pause lies between.
        func join(_ i: Int) -> Bool {
            guard i >= 0, i + 1 < pieces.count else { return false }
            let a = pieces[i], b = pieces[i + 1]
            guard a.target.isSameWork(as: b.target) else { return false }
            if a.end != b.start {
                guard a.reason == .idle, b.start.timeIntervalSince(a.end) <= bridge,
                      !blockers.contains(where: { $0.0 < b.start && $0.1 > a.end }) else { return false }
            }
            if a.target.repoId == nil { pieces[i].target = b.target }
            pieces[i].end = b.end
            pieces[i].reason = b.reason
            pieces[i].parts += b.parts
            pieces.remove(at: i + 1)
            return true
        }
        func joinAround(_ i: Int) {
            while join(i) {}
            while join(i - 1) {}   // what followed was not the same work, so this ends the run
        }
        func touches(_ i: Int) -> Bool { i >= 0 && i + 1 < pieces.count && pieces[i].end == pieces[i + 1].start }

        for piece in all {
            pieces.append(piece)
            _ = join(pieces.count - 2)
        }
        pieces.removeAll { $0.length == 0 }   // a glance whose pause was not bridged
        // fold short pieces into their longer neighbour, the shortest first
        while let i = pieces.indices.filter({ pieces[$0].length < minimum && (touches($0 - 1) || touches($0)) })
            .min(by: { pieces[$0].length < pieces[$1].length }) {
            let before = touches(i - 1) ? pieces[i - 1].length : -1, after = touches(i) ? pieces[i + 1].length : -1
            pieces[i].target = pieces[before >= after ? i - 1 : i + 1].target
            joinAround(i)
        }
        // testing time takes the issue worked on right before, else right after
        var i = 0
        while i < pieces.count {
            let target = pieces[i].target
            func offers(_ j: Int) -> Bool { pieces[j].target.projectId == target.projectId && pieces[j].target.issue != nil }
            if target.projectId != nil, target.issue == nil {
                if touches(i - 1), offers(i - 1) {
                    pieces[i].target = pieces[i - 1].target
                } else if touches(i), offers(i + 1) {
                    pieces[i].target = pieces[i + 1].target
                }
                if pieces[i].target.issue != nil {
                    joinAround(i)
                    continue   // joining may have moved another piece to `i`
                }
            }
            i += 1
        }
        return pieces.filter { $0.length >= minimum }.map { piece in
            // named after its longest part that is this work, not after something folded into it
            let own = piece.parts.filter { $0.target.isSameWork(as: piece.target) }
            let main = (own.isEmpty ? piece.parts : own).max { $0.length < $1.length }!
            var site: String?
            if case .site(let name) = main.clue { site = name }
            return Block(startUTC: piece.start, endUTC: piece.end, projectId: piece.target.projectId, repoId: piece.target.repoId,
                         issueNumber: piece.target.issue, issueTitle: piece.target.title, app: main.app, clue: main.clue.text, site: site)
        }
    }

    // MARK: time

    /// What is left of [from, to) without the given ranges, which are sorted by start.
    private static func subtract(_ ranges: [(Date, Date)], from: Date, to: Date) -> [(Date, Date)] {
        var rest: [(Date, Date)] = []
        var start = from
        for (a, b) in ranges where b > start && a < to {
            if a > start { rest.append((start, a)) }
            start = max(start, b)
        }
        if start < to { rest.append((start, to)) }
        return rest
    }

    private static func midnights(from: Date, to: Date, _ calendar: Calendar) -> [Date] {
        var result: [Date] = []
        var day = calendar.startOfDay(for: from)
        while let next = calendar.date(byAdding: .day, value: 1, to: day), next < to {
            result.append(next)
            day = next
        }
        return result
    }

    private static func relevantPrompts(_ input: BlockInput, _ spans: [DesktopSpan]) -> [ActivityLine] {
        guard let first = spans.first?.startUTC, let last = spans.map(\.endUTC).max() else { return [] }
        return input.prompts.filter { $0.date > first - promptLifetime && $0.date < last }.sorted { $0.date < $1.date }
    }

    // MARK: from clue to project and issue

    /// R26. Deleted projects and repositories count as unknown.
    private struct Resolver {
        private struct IssueKey: Hashable { var repoId: Int64; var number: Int }
        private let projects: Set<Int64>
        private let repos: [String: Repo]
        private let titles: [IssueKey: String]
        private let sites: [String: Int64]

        init(_ input: BlockInput) {
            projects = Set(input.projects.filter { $0.deletedAt == nil }.compactMap(\.id))
            repos = Dictionary(input.repos.filter { $0.deletedAt == nil }.map { ($0.fullName.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            titles = Dictionary(input.issues.map { (IssueKey(repoId: $0.repoId, number: $0.number), $0.title) }, uniquingKeysWith: { a, _ in a })
            sites = Dictionary(input.sites.map { ($0.site, $0.projectId) }, uniquingKeysWith: { a, _ in a })
        }

        func target(_ clue: Clue, app: String) -> Target {
            var target = Target(key: clue == .app ? app : clue.text)
            switch clue {
            case .app, .folder: break
            case .site(let site):
                if let project = sites[site], projects.contains(project) { target.projectId = project }
            case .repo(let name, let number, let branch):
                guard let repo = repos[name.lowercased()], let repoId = repo.id, let project = repo.projectId,
                      projects.contains(project) else { break }
                target.projectId = project
                target.repoId = repoId
                if let number {   // an address names the issue, a branch only suggests one
                    target.issue = number
                    target.title = titles[IssueKey(repoId: repoId, number: number)]
                } else if let number = branch.flatMap(NudgeRules.issueNumber(inBranch:)),
                          let title = titles[IssueKey(repoId: repoId, number: number)] {
                    target.issue = number
                    target.title = title
                }
            }
            return target
        }
    }
}
