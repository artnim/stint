import Foundation
import Observation
import TimeCore
import UserNotifications

/// Polls the Claude Code prompt log once a minute and posts a notification when the timer and the work disagree.
@Observable @MainActor
final class NudgeController: NSObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "nudgesEnabled"
    nonisolated static let defaultLogURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/prompt-activity.tsv")
    static let shared = NudgeController()

    private(set) var permissionDenied = false

    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private var logURL = NudgeController.defaultLogURL
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var silencedUntil: [String: Date] = [:]   // in memory: a relaunch clears it
    @ObservationIgnored private var pendingSince = Date()
    @ObservationIgnored private var pendingToken = ""   // ties a banner to the nudge it was posted for
    private var center: UNUserNotificationCenter { .current() }

    func start(state: AppState, logURL: URL = NudgeController.defaultLogURL) {
        guard timer == nil else { return }
        self.state = state
        self.logURL = logURL
        center.delegate = self
        center.removeAllDeliveredNotifications()   // buttons of a banner from before a relaunch do nothing
        Task {
            if UserDefaults.standard.bool(forKey: Self.enabledKey),
               await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            await refreshPermission()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
    }

    func setEnabled(_ on: Bool) async {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if !on { clearPending() }
        if on { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
        await refreshPermission()
    }

    /// Returns whether a notification can be shown. An open permission prompt is not a denial.
    @discardableResult
    func refreshPermission() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        permissionDenied = status == .denied
        return status == .authorized || status == .provisional
    }

    func tick() async {
        guard UserDefaults.standard.bool(forKey: Self.enabledKey), let state else { return }
        guard await refreshPermission() else { clearPending(); return }
        let now = Date()
        if let pending = state.pendingNudge {
            var resolved = now.timeIntervalSince(pendingSince) > NudgeRules.silence
            switch pending {
            case .noTimer: if state.running != nil { resolved = true }
            case .wrongProject(let entry, _, _): if state.running?.uuid != entry.uuid { resolved = true }
            }
            if resolved { clearPending() }
            return
        }
        let input = NudgeInput(activity: ActivityLog.read(at: logURL), running: state.running, repos: state.repos,
                               issues: state.allIssueRows.map(\.issue), previousEnd: try? state.db.latestEndUTC(),
                               silencedUntil: silencedUntil, now: now)
        guard let nudge = NudgeRules.evaluate(input) else { return }
        silencedUntil[nudge.repoKey] = now.addingTimeInterval(NudgeRules.silence)
        state.pendingNudge = nudge
        pendingSince = now
        pendingToken = UUID().uuidString
        await post(nudge, state: state, token: pendingToken)
    }

    private func clearPending() {
        state?.pendingNudge = nil
        center.removeAllDeliveredNotifications()
    }

    private func post(_ nudge: Nudge, state: AppState, token: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Stint"
        content.sound = .default
        content.userInfo = ["token": token]
        let category: UNNotificationCategory
        switch nudge {
        case .noTimer(let repo, _, let issue, let startAt):
            content.body = "No timer running — you are working in \(repo.fullName) since \(startAt.formatted(date: .omitted, time: .shortened))"
            content.categoryIdentifier = "nudge.noTimer"
            let title = issue.map { "Start #\($0.number)" } ?? "Start \(state.projectName(repo.projectId))"
            category = UNNotificationCategory(identifier: "nudge.noTimer", actions: [
                UNNotificationAction(identifier: "start", title: title),
                UNNotificationAction(identifier: "dismiss", title: "Not now"),
            ], intentIdentifiers: [], options: [.customDismissAction])
        case .wrongProject(let running, let repoFullName, let stopAt):
            content.body = "Timer runs on \(state.projectName(running.projectId)), but you are working in \(repoFullName)"
            content.categoryIdentifier = "nudge.wrongProject"
            category = UNNotificationCategory(identifier: "nudge.wrongProject", actions: [
                UNNotificationAction(identifier: "stop", title: "Stop at \(stopAt.formatted(date: .omitted, time: .shortened))"),
                UNNotificationAction(identifier: "dismiss", title: "Keep running"),
            ], intentIdentifiers: [], options: [.customDismissAction])
        }
        center.setNotificationCategories([category])   // titles are dynamic, so register right before posting
        _ = await center.notificationCategories()   // registration is asynchronous; wait for it before add
        do {
            try await center.add(UNNotificationRequest(identifier: "nudge", content: content, trigger: nil))
        } catch {
            state.pendingNudge = nil
            silencedUntil[nudge.repoKey] = nil
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let token = response.notification.request.content.userInfo["token"] as? String
        await MainActor.run {
            guard let state, let pending = state.pendingNudge, token == pendingToken else { return }
            switch (action, pending) {
            case ("start", .noTimer), ("stop", .wrongProject): state.perform { try state.db.apply(pending) }
            default: break
            }
            state.pendingNudge = nil
        }
    }
}
