import Foundation
import GRDB

/// What the front window says about the work (R24). Never a title, a path or a full address.
public enum Clue: Equatable, Hashable {
    case app                                           // nothing but the app name
    case folder(String)
    case repo(String, number: Int?, branch: String?)   // "owner/name"
    case site(String)                                  // "localhost:5005" or a linked host

    /// What to show; "" when only the app is known.
    public var text: String {
        switch self {
        case .app: return ""
        case .folder(let name): return name
        case .repo(let name, let number, _): return number.map { "\(name) #\($0)" } ?? name
        case .site(let site): return site
        }
    }
}

/// A stretch of time with the same app and clue in front. Local only, never synced.
public struct DesktopSpan: Codable, Identifiable, Equatable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "desktopSpan"
    /// Why the span ended. Only a pause after `idle` can be bridged (R28.3).
    public enum EndReason: String, Codable { case next, idle, stopped }

    public var id: Int64?
    public var startUTC: Date
    public var endUTC: Date
    public var app: String
    public var repo: String?
    public var number: Int?
    public var branch: String?
    public var site: String?
    public var folder: String?
    public var endReason: EndReason
    public var removedAt: Date?

    public init(id: Int64? = nil, startUTC: Date, endUTC: Date, app: String, clue: Clue,
                endReason: EndReason = .next, removedAt: Date? = nil) {
        self.id = id; self.startUTC = startUTC; self.endUTC = endUTC; self.app = app
        self.endReason = endReason; self.removedAt = removedAt
        switch clue {
        case .app: break
        case .folder(let name): folder = name
        case .repo(let name, let number, let branch): repo = name; self.number = number; self.branch = branch
        case .site(let site): self.site = site
        }
    }

    public var clue: Clue {
        if let repo { return .repo(repo, number: number, branch: branch) }
        if let site { return .site(site) }
        if let folder { return .folder(folder) }
        return .app
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// R27: a host, or host and port, that belongs to a project. Local only, never synced.
public struct LinkedSite: Codable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "linkedSite"
    public var site: String
    public var projectId: Int64
    public var id: String { site }

    public init(site: String, projectId: Int64) {
        self.site = site; self.projectId = projectId
    }

    /// "https://Staging.example.com/x" -> "staging.example.com"; keeps a port; nil when there is no host.
    public static func normalize(_ input: String) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: s.contains("://") ? s : "https://\(s)"),
              let host = parts.host?.lowercased(), !host.isEmpty,
              host.allSatisfy({ $0.isLetter || $0.isNumber || ".-".contains($0) })
        else { return nil }
        return parts.port.map { "\(host):\($0)" } ?? host
    }
}

/// Everything one click on × took away.
public struct Removal: Identifiable, Equatable {
    public var removedAt: Date
    public var startUTC: Date
    public var endUTC: Date
    public var label: String
    public var id: Date { removedAt }
}
