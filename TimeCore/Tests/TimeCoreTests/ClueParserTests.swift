import XCTest
@testable import TimeCore

final class ClueParserTests: XCTestCase {
    private func address(_ s: String, _ linked: Set<String> = []) -> Clue { ClueParser.clue(forAddress: s, linkedSites: linked) }

    func testGitHubAddresses() {
        XCTAssertEqual(address("https://github.com/AltensoSCM/AltensoSCM/pull/2010/files"), .repo("AltensoSCM/AltensoSCM", number: 2010, branch: nil))
        XCTAssertEqual(address("https://github.com/a/b/issues/12#issuecomment-1"), .repo("a/b", number: 12, branch: nil))
        XCTAssertEqual(address("https://github.com/a/b/tree/main"), .repo("a/b", number: nil, branch: nil))
    }
    func testGitHubPagesThatAreNoRepo() {
        for path in ["", "/", "/notifications", "/settings/tokens", "/orgs/x/repositories", "/marketplace/y", "/search/z",
                     "/pulls/assigned", "/issues/assigned", "/users/x", "/sponsors/x", "/apps/x", "/login/oauth",
                     "/password_reset/SECRET", "/account_verifications/confirm", "/sessions/two-factor", "/enterprises/acme", "/copilot/c/1",
                     "/advisories/GHSA-1", "/security/advanced-security", "/user-attachments/assets/1", "/join/x", "/contact/x", "/about/x",
                     "/site/terms", "/solutions/x", "/resources/x", "/customer-stories/x", "/projects/x", "/repos/x", "/any_thing/x"] {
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

    // MARK: git folders

    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ClueParserTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// Writes a text file below the temporary folder and returns its path.
    @discardableResult
    private func write(_ path: String, _ text: String = "") throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    private func config(_ url: String) -> String {
        "[core]\n\tbare = false\n[remote \"upstream\"]\n\turl = git@github.com:x/y.git\n[remote \"origin\"]\n\turl = \(url)\n\tfetch = +refs/heads/*\n[branch \"main\"]\n\tremote = origin\n"
    }

    func testGitFolderInACheckout() throws {
        try write("repo/.git/HEAD", "ref: refs/heads/fix/1528-x\n")
        for url in ["git@github.com:a/b.git", "https://github.com/a/b", "https://user:secret@github.com/a/b.git", "ssh://git@github.com/a/b.git"] {
            try write("repo/.git/config", config(url))
            XCTAssertEqual(ClueParser.clue(forFile: try write("repo/src/deep/x.swift")), .repo("a/b", number: nil, branch: "fix/1528-x"), url)
        }
        XCTAssertEqual(ClueParser.clue(forFile: root.appendingPathComponent("repo").path), .repo("a/b", number: nil, branch: "fix/1528-x"))
    }

    func testGitFolderInAWorktree() throws {
        try write("repo/.git/HEAD", "ref: refs/heads/main\n")
        try write("repo/.git/config", config("git@github.com:a/b.git"))
        try write("repo/.git/worktrees/w/HEAD", "ref: refs/heads/gh-issue-1841-y\n")
        try write("repo/.git/worktrees/w/commondir", "../..\n")
        try write("tree/.git", "gitdir: \(root.path)/repo/.git/worktrees/w\n")
        XCTAssertEqual(ClueParser.clue(forFile: try write("tree/src/x.swift")), .repo("a/b", number: nil, branch: "gh-issue-1841-y"))
    }

    func testGitFolderOddCases() throws {
        try write("detached/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        try write("detached/.git/config", config("git@github.com:a/b.git"))
        XCTAssertEqual(ClueParser.clue(forFile: try write("detached/x.swift")), .repo("a/b", number: nil, branch: nil))

        try write("noorigin/.git/HEAD", "ref: refs/heads/main\n")
        try write("noorigin/.git/config", "[remote \"upstream\"]\n\turl = git@github.com:x/y.git\n")
        XCTAssertEqual(ClueParser.clue(forFile: try write("noorigin/src/x.swift")), .folder("noorigin"))

        try write("gitlab/.git/HEAD", "ref: refs/heads/main\n")
        for url in ["git@gitlab.com:a/b.git", "https://github.com.evil.org/a/b", "https://gitlab.com/github.com/b"] {
            try write("gitlab/.git/config", config(url))
            XCTAssertEqual(ClueParser.clue(forFile: try write("gitlab/src/x.swift")), .folder("gitlab"), url)
        }

        try write("broken/.git", "gitdir: /nowhere/at/all\n")
        XCTAssertEqual(ClueParser.clue(forFile: try write("broken/src/x.swift")), .folder("broken"))

        // a deleted worktree inside the main checkout must not take that checkout's branch
        XCTAssertEqual(ClueParser.clue(forFile: root.appendingPathComponent("detached/worktrees/gone/x.swift").path), .folder("gone"))

        XCTAssertEqual(ClueParser.clue(forFile: try write("plain/src/x.swift")), .folder("src"))
        XCTAssertEqual(ClueParser.clue(forFile: root.appendingPathComponent("plain").path), .folder("plain"))
        XCTAssertEqual(ClueParser.clue(forFile: root.appendingPathComponent("gone/x.swift").path), .folder("gone"))
    }

    // MARK: Rider

    func testRiderFolder() {
        func entry(_ folder: String, opened: Bool, activated: Int) -> String {
            """
            <entry key="$USER_HOME$/\(folder)/Altenso.SCM.slnx"><value>
              <RecentProjectMetaInfo displayName="Altenso.SCM"\(opened ? " opened=\"true\"" : "")>
                <option name="activationTimestamp" value="\(activated)" />
              </RecentProjectMetaInfo></value></entry>
            """
        }
        let xml = "<application><component name=\"RiderRecentProjectsManager\"><option name=\"additionalInfo\"><map>"
            + entry("closed", opened: false, activated: 300) + entry("code/new", opened: true, activated: 200) + entry("code/old", opened: true, activated: 100)
            + "</map></option></component></application>"
        func folder(_ title: String, _ xml: String) -> String? {
            ClueParser.riderFolder(windowTitle: title, recentSolutions: Data(xml.utf8), home: "/Users/me")
        }
        XCTAssertEqual(folder("Altenso.SCM – GlobalUsings.cs", xml), "/Users/me/code/new")
        XCTAssertEqual(folder("Altenso.SCM", xml), "/Users/me/code/new")
        XCTAssertNil(folder("Altenso.SCM.Tools – x.cs", xml))
        XCTAssertNil(folder("Other – x.cs", xml))
        XCTAssertNil(folder("Altenso.SCM – x.cs", "<application><component"))
    }
}
