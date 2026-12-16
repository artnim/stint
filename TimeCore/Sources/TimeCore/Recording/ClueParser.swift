import Foundation

/// Turns browser addresses, file paths and Rider's settings into clues (R24). Reads files, writes nothing.
public enum ClueParser {
    /// First path components on github.com that are pages of GitHub itself, not repository owners.
    private static let githubPages: Set<String> = [
        "settings", "notifications", "orgs", "marketplace", "search", "pulls", "issues", "users", "sponsors", "apps",
        "login", "explore", "topics", "trending", "collections", "features", "enterprise", "organizations", "account",
        "codespaces", "new", "stars", "dashboard", "about", "advisories", "assets", "blog", "contact", "copilot",
        "customer-stories", "edu", "education", "enterprises", "events", "gist", "github-copilot", "invitations", "join",
        "logout", "mcp", "mobile", "models", "nonprofit", "oauth", "open-source", "partners", "premium-support", "pricing",
        "projects", "raw", "readme", "repos", "resources", "security", "session", "sessions", "signup", "site", "solutions",
        "spark", "team", "user-attachments", "watching", "why-github",
    ]
    /// Owner names hold letters, digits and hyphens; this also keeps pages like /password_reset/<token> out.
    private static func isOwner(_ name: String) -> Bool {
        name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } && !githubPages.contains(name.lowercased())
    }

    public static func clue(forAddress address: String, linkedSites: Set<String>) -> Clue {
        guard let url = URLComponents(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host?.lowercased(), !host.isEmpty else { return .app }
        if host == "github.com" {
            let path = url.path.split(separator: "/").map(String.init)
            guard path.count >= 2, isOwner(path[0]) else { return .app }
            let number = path.count >= 4 && ["pull", "issues"].contains(path[2]) ? Int(path[3]) : nil
            return .repo("\(path[0])/\(path[1])", number: number, branch: nil)
        }
        let site = url.port.map { "\(host):\($0)" } ?? host
        if host == "localhost" || linkedSites.contains(site) { return .site(site) }
        return linkedSites.contains(host) ? .site(host) : .app
    }

    /// Repository and branch of a file or folder; the folder's name when it is in no GitHub repository.
    public static func clue(forFile path: String) -> Clue {
        let url = URL(fileURLWithPath: path)
        var isFolder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
        let start = exists && isFolder.boolValue ? url : url.deletingLastPathComponent()

        // a deleted worktree lies inside another checkout: climbing up would give that one's branch
        guard FileManager.default.fileExists(atPath: start.path) else { return .folder(start.lastPathComponent) }
        var folder = start
        while !FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            guard folder.path != "/" else { return .folder(start.lastPathComponent) }
            folder.deleteLastPathComponent()
        }
        guard let (repo, branch) = gitHubRepo(at: folder) else { return .folder(folder.lastPathComponent) }
        return .repo(repo, number: nil, branch: branch)
    }

    private static func gitHubRepo(at folder: URL) -> (String, String?)? {
        func text(_ url: URL) -> String? {
            (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var gitDir = folder.appendingPathComponent(".git")
        if let pointer = text(gitDir), pointer.hasPrefix("gitdir:") {   // a worktree or submodule
            let target = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = URL(fileURLWithPath: target, relativeTo: folder)
        }
        let common = text(gitDir.appendingPathComponent("commondir")).map { URL(fileURLWithPath: $0, relativeTo: gitDir) } ?? gitDir
        guard let head = text(gitDir.appendingPathComponent("HEAD")),
              let config = text(common.appendingPathComponent("config")),
              let origin = originURL(inConfig: config), host(ofRemote: origin) == "github.com",
              let repo = ActivityLog.repoFullName(fromRemote: origin) else { return nil }
        let prefix = "ref: refs/heads/"
        return (repo, head.hasPrefix(prefix) ? String(head.dropFirst(prefix.count)) : nil)
    }

    private static func originURL(inConfig config: String) -> String? {
        var inOrigin = false
        for line in config.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("[") {
                inOrigin = line == "[remote \"origin\"]"
            } else if inOrigin, let eq = line.firstIndex(of: "="), line[..<eq].trimmingCharacters(in: .whitespaces) == "url" {
                return line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func host(ofRemote remote: String) -> String? {
        if remote.contains("://") { return URLComponents(string: remote)?.host?.lowercased() }
        guard let at = remote.firstIndex(of: "@"), let colon = remote[at...].firstIndex(of: ":") else { return nil }
        return remote[remote.index(after: at)..<colon].lowercased()
    }

    /// Folder of the open Rider solution whose display name starts the window title; the one activated last wins.
    public static func riderFolder(windowTitle: String, recentSolutions: Data, home: String) -> String? {
        let reader = RecentSolutionsReader()
        let parser = XMLParser(data: recentSolutions)
        parser.delegate = reader
        guard parser.parse() else { return nil }
        let match = reader.solutions.filter { s in
            s.opened && !s.name.isEmpty
                && (windowTitle == s.name || windowTitle.hasPrefix("\(s.name) –") || windowTitle.hasPrefix("\(s.name) ["))
        }.max { $0.activated < $1.activated }
        return match.map {
            URL(fileURLWithPath: $0.path.replacingOccurrences(of: "$USER_HOME$", with: home)).deletingLastPathComponent().path
        }
    }
}

private final class RecentSolutionsReader: NSObject, XMLParserDelegate {
    struct Solution { var path: String; var name = ""; var opened = false; var activated: Int64 = 0 }
    var solutions: [Solution] = []

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        if element == "entry", let key = attributes["key"] { solutions.append(Solution(path: key)) }
        guard !solutions.isEmpty else { return }
        let last = solutions.count - 1
        if element == "RecentProjectMetaInfo" {
            solutions[last].name = attributes["displayName"] ?? ""
            solutions[last].opened = attributes["opened"] == "true"
        } else if element == "option", attributes["name"] == "activationTimestamp" {
            solutions[last].activated = attributes["value"].flatMap { Int64($0) } ?? 0
        }
    }
}
