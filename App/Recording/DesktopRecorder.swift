import AppKit
import ApplicationServices
import Observation
import TimeCore

/// Looks at the front window every 5 seconds while recording is on and hands what it sees to `SpanRecorder` (R24, R25).
@Observable @MainActor
final class DesktopRecorder {
    static let enabledKey = "desktopRecordingEnabled"
    static let shared = DesktopRecorder()
    /// The App Store sandbox blocks reading other apps' windows.
    static var isAvailable: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil }

    private(set) var accessibilityAllowed = AXIsProcessTrusted()
    /// Browser name -> allowed; only browsers that were asked already.
    private(set) var browserAccess: [String: Bool] = [:]
    private(set) var problem: String?

    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private var recorder: SpanRecorder?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var looking = false
    @ObservationIgnored private var prunedOn: Date?
    @ObservationIgnored private let queue = DispatchQueue(label: "io.artnim.stint.front-window", qos: .utility)

    private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    func start(state: AppState) {
        guard Self.isAvailable, timer == nil else { return }
        self.state = state
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)   // also while a menu is open
        self.timer = timer
        tick()
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        }
        tick()
    }

    func refreshPermission() {
        let allowed = AXIsProcessTrusted()
        if allowed != accessibilityAllowed { accessibilityAllowed = allowed }
    }

    /// Ends the open span: switched off, locked, quit.
    func stop() {
        guard let recorder else { return }
        self.recorder = nil
        attempt { try recorder.stop() }
    }

    private func tick() {
        guard let state else { return }
        prune(state.db)
        refreshPermission()
        if let recorder, recorder.db !== state.db { stop() }   // another database was opened in Settings
        guard isEnabled, accessibilityAllowed, !Self.isAway else { return stop() }
        guard !looking, let app = NSWorkspace.shared.frontmostApplication, let bundleId = app.bundleIdentifier else { return }

        let now = Date(), idle = Self.idleTime
        let name = app.localizedName ?? bundleId, pid = app.processIdentifier
        let sites = Set(((try? state.db.linkedSites()) ?? []).map(\.site))
        looking = true
        queue.async { [weak self] in
            let (clue, allowed) = FrontWindow.clue(bundleId: bundleId, pid: pid, linkedSites: sites)
            Task { @MainActor in self?.record(name, bundleId, clue, allowed, idle: idle, at: now) }
        }
    }

    private func record(_ app: String, _ bundleId: String, _ clue: Clue, _ allowed: Bool?, idle: TimeInterval, at now: Date) {
        looking = false
        if let allowed, let browser = FrontWindow.browser(for: bundleId) {
            let name = NSRunningApplication.runningApplications(withBundleIdentifier: browser).first?.localizedName ?? app
            if browserAccess[name] != allowed { browserAccess[name] = allowed }
        }
        // the answer can take seconds: recording may have been switched off or the screen locked meanwhile
        guard let state, isEnabled, accessibilityAllowed, !Self.isAway else { return }
        attempt {
            if recorder == nil { recorder = try SpanRecorder(db: state.db) }
            try recorder?.look(app: app, clue: clue, idle: idle, at: now)
        }
    }

    private func attempt(_ block: () throws -> Void) {
        do { try block(); if problem != nil { problem = nil } } catch { problem = "Recording failed: \(error.localizedDescription)" }
    }

    /// R31: at launch and when the day changes.
    private func prune(_ db: AppDatabase) {
        let today = Calendar.current.startOfDay(for: Date())
        guard prunedOn != today else { return }
        prunedOn = today
        attempt { try db.pruneSpans(now: Date(), calendar: .current) }
    }

    /// Screen locked, display asleep, or another user in front. Asked at every look, so no missed notification can leave it stuck.
    private static var isAway: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return session["CGSSessionScreenIsLocked"] as? Bool == true
            || session[kCGSessionOnConsoleKey as String] as? Bool == false
            || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// Seconds since the last key press, click, scroll or mouse movement.
    private static var idleTime: TimeInterval {
        [CGEventType.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min()!
    }
}
