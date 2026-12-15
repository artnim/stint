import Foundation

/// One prompt logged by the Claude Code hook: when, where, on which branch, in which repo.
public struct ActivityLine: Equatable {
    public var date: Date
    public var cwd: String
    public var branch: String          // "" on a detached HEAD
    public var repoFullName: String    // "owner/name" as written in the remote URL
    public var repoKey: String { repoFullName.lowercased() }

    public init(date: Date, cwd: String, branch: String, repoFullName: String) {
        self.date = date
        self.cwd = cwd
        self.branch = branch
        self.repoFullName = repoFullName
    }
}

/// Reads the tab-separated prompt log: `ISO date \t cwd \t branch \t remote URL`.
public enum ActivityLog {
    /// "owner/name" from the last two path components of a remote URL; nil without a host or two components.
    public static func repoFullName(fromRemote url: String) -> String? {
        var s = url
        if s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        let path: Substring
        if let r = s.range(of: "://") {
            // drop the host, keep what follows its first "/"
            guard let slash = s[r.upperBound...].firstIndex(of: "/") else { return nil }
            path = s[slash...]
        } else if let at = s.firstIndex(of: "@"), let colon = s[at...].firstIndex(of: ":") {
            path = s[s.index(after: colon)...]   // scp form: user@host:path
        } else {
            return nil
        }
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == ":" })
        guard parts.count >= 2 else { return nil }
        return parts.suffix(2).joined(separator: "/")
    }

    public static func parse(_ text: String) -> [ActivityLine] {
        let formatter = ISO8601DateFormatter()
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 4,
                  let date = formatter.date(from: String(f[0])),
                  let repo = repoFullName(fromRemote: String(f[3]))
            else { return nil }
            return ActivityLine(date: date, cwd: String(f[1]), branch: String(f[2]), repoFullName: repo)
        }
    }

    /// Parses the last `maxBytes` of the log, without prompts before `since`; a missing or unreadable file gives `[]`. Never writes.
    public static func read(at url: URL, maxBytes: Int = 65_536, since: Date? = nil) -> [ActivityLine] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
            try handle.seek(toOffset: offset)
            guard let data = try handle.readToEnd() else { return [] }
            // a line cut by the offset has fewer than four fields or a broken timestamp, so parse skips it
            let text = String(decoding: data, as: UTF8.self)
            guard let since else { return parse(text) }
            // the timestamps sort as text; comparing them first saves parsing years of prompts
            let first = ISO8601DateFormatter().string(from: since)
            return parse(text.split(separator: "\n").filter { $0 >= first }.joined(separator: "\n"))
        } catch {
            return []
        }
    }
}
