import AppKit
import ApplicationServices
import TimeCore

/// Asks the front app what is open in it. Every call may take seconds (an app that hangs, a permission prompt),
/// so call it off the main thread, and from one queue only: NSAppleScript is not thread-safe.
enum FrontWindow {
    private static let chrome = "com.google.Chrome"
    private static let safari = "com.apple.Safari"
    private static let brave = "com.brave.Browser"
    private static var scripts: [String: NSAppleScript] = [:]

    /// The browser to ask for `bundleId`; a Chrome app ("GitHub") is a window of Chrome.
    static func browser(for bundleId: String) -> String? {
        if [chrome, safari, brave].contains(bundleId) { return bundleId }
        return bundleId.hasPrefix("\(chrome).app.") ? chrome : nil
    }

    /// `allowed` is nil when no browser was asked or it gave no clear answer.
    static func clue(bundleId: String, pid: pid_t, linkedSites: Set<String>) -> (clue: Clue, allowed: Bool?) {
        if let browser = browser(for: bundleId) {
            let (address, allowed) = address(in: browser, isApp: bundleId != browser)
            return (address.map { ClueParser.clue(forAddress: $0, linkedSites: linkedSites) } ?? .app, allowed)
        }
        switch bundleId {
        case "com.microsoft.VSCode":
            guard let document = windowAttribute(kAXDocumentAttribute, pid: pid) else { return (.app, nil) }
            let path = document.hasPrefix("file:") ? URL(string: document)?.path : document
            return (path.map { $0.hasPrefix("/") ? ClueParser.clue(forFile: $0) : .app } ?? .app, nil)
        case "com.jetbrains.rider":
            guard let title = windowAttribute(kAXTitleAttribute, pid: pid), let data = recentSolutions(),
                  let folder = ClueParser.riderFolder(windowTitle: title, recentSolutions: data, home: NSHomeDirectory()),
                  FileManager.default.fileExists(atPath: folder)
            else { return (.app, nil) }
            return (ClueParser.clue(forFile: folder), nil)
        default:
            return (.app, nil)
        }
    }

    // MARK: browsers

    private static func address(in browser: String, isApp: Bool) -> (String?, Bool?) {
        // `tell application` would start a browser that has just quit
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: browser).isEmpty else { return (nil, nil) }
        let key = isApp ? "\(browser).app" : browser
        let script = scripts[key] ?? NSAppleScript(source: source(browser, isApp: isApp))
        scripts[key] = script
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        guard let error else { return (result?.stringValue, true) }
        return (nil, error[NSAppleScript.errorNumber] as? Int == errAEEventNotPermitted ? false : nil)
    }
    private static let errAEEventNotPermitted = -1743

    private static func source(_ browser: String, isApp: Bool) -> String {
        let body: String
        if browser == safari {
            body = "return URL of current tab of front window"
        } else {
            // the window of a Chrome app has no name; with several there is no telling which one is in front
            let pick = isApp ? """
                set found to {}
                repeat with w in windows
                    if name of w is "" then set end of found to contents of w
                end repeat
                if (count of found) is not 1 then return ""
                set w to item 1 of found
                """ : "set w to front window"
            body = """
                \(pick)
                if mode of w is "incognito" then return ""
                return URL of active tab of w
                """
        }
        return """
            with timeout of 3 seconds
                tell application id "\(browser)"
                    \(body)
                end tell
            end timeout
            """
    }

    // MARK: editors

    private static func windowAttribute(_ name: String, pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var window: CFTypeRef?, value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let element = window as! AXUIElement   // checked above
        AXUIElementSetMessagingTimeout(element, 1)
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Rider's list of solutions, from the version used last.
    private static func recentSolutions() -> Data? {
        let files = FileManager.default
        let folder = URL.applicationSupportDirectory.appending(path: "JetBrains")
        func changed(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        return ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Rider") }
            .map { $0.appending(path: "options/recentSolutions.xml") }
            .filter { files.fileExists(atPath: $0.path) }
            .max { changed($0) < changed($1) }
            .flatMap { try? Data(contentsOf: $0) }
    }
}
