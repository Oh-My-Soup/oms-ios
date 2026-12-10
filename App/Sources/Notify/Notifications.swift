import Foundation
import OmsProtocol
import UIKit
import UserNotifications

/*
 * Local notifications (port of notify/Notifications.kt + NotificationActionReceiver.kt).
 *
 * iOS has no channels and no ongoing foreground-service notification; what maps over:
 * - needs-input: tool approvals get the "Approve…" / "Deny" actions (approve requires an unlocked
 *   device, like Android's setAuthenticationRequired); other questions just open the app.
 *   Previews are hidden on the lock screen by default; the category placeholder plays the role of
 *   Android's public version ("oms needs your input").
 * - turn finished, session ended/failed.
 * Posting rules mirror CollabService: needs-input and turn-finished only while the app is not
 * active; session-ended always, but quietly (notification list only) while the app is active.
 * Each kind can be turned off in Settings › Notifications (checked when posting).
 * Nothing here logs link or request contents.
 */
enum AppNotifications {
    static let actionApprove = "approve"
    static let actionDeny = "deny"

    static let keyRoomId = "roomId"
    static let keyReqId = "reqId"
    static let keyApproveLabel = "approveLabel"
    static let keyDenyLabel = "denyLabel"
    static let keySilent = "silent"

    private static let categoryNeedsInput = "needs_input"
    private static let categoryStatus = "status"
    private static let requestPrefix = "req:"
    private static let idTurnDone = "turn_done"
    private static let idSessionEnded = "session_ended"
    private static let idBackgroundPaused = "background_paused"

    /// Request titles can be long (whole file contents); keep notification payloads small.
    private static let maxBodyChars = 1500

    private static var center: UNUserNotificationCenter { .current() }

    // MARK: Setup

    /// Approval categories exist per label combination, since iOS action titles are fixed per category.
    static func registerCategories() {
        let placeholder = AppStrings.notifNeedsInputPublic
        var categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(
                identifier: categoryNeedsInput, actions: [], intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: placeholder, options: []
            ),
            UNNotificationCategory(identifier: categoryStatus, actions: [], intentIdentifiers: [], options: []),
        ]
        for approve in [nil, "Approve Once", "Approve"] as [String?] {
            for deny in [nil, "Deny"] as [String?] where approve != nil || deny != nil {
                var actions: [UNNotificationAction] = []
                if let approve {
                    // Approving runs a command on the user's computer: require an unlocked device.
                    actions.append(UNNotificationAction(
                        identifier: actionApprove, title: approve, options: [.authenticationRequired],
                        icon: UNNotificationActionIcon(systemImageName: "checkmark")
                    ))
                }
                if let deny {
                    actions.append(UNNotificationAction(
                        identifier: actionDeny, title: deny, options: [.destructive],
                        icon: UNNotificationActionIcon(systemImageName: "xmark")
                    ))
                }
                categories.insert(UNNotificationCategory(
                    identifier: approvalCategory(approve: approve, deny: deny), actions: actions,
                    intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: placeholder, options: []
                ))
            }
        }
        center.setNotificationCategories(categories)
    }

    private static func approvalCategory(approve: String?, deny: String?) -> String {
        "approval:\(approve ?? "-"):\(deny ?? "-")"
    }

    // MARK: Permission

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// True when the user can't currently see notifications (never asked, or turned off).
    static func isBlocked(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: return false
        default: return true
        }
    }

    static func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// True while the app is in the foreground and active (Android: any activity visible).
    @MainActor static var appIsActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    // MARK: Builders

    /// Title shown for a session: the agent session title, else the relay/room label.
    static func sessionTitle(_ state: SessionUiState?) -> String {
        if let title = state?.header?.title, !title.isWhitespaceOnly { return title }
        if let label = state?.hostLabel, !label.isWhitespaceOnly { return label }
        return AppStrings.sessionDefaultTitle
    }

    static func postNeedsInput(roomId: String, sessionTitle: String, request: PendingRequest) {
        guard AppSettings.approvalsNotificationsEnabled else { return }
        let lines = request.title.components(separatedBy: "\n")
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        var body = rest
        if request.isApproval {
            let tool = request.approvalTool ?? ""
            title = AppStrings.notifApproveTitle(tool.isWhitespaceOnly ? "tool" : tool)
        } else {
            title = AppStrings.notifAskingTitle((lines.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            if body.isEmpty { body = request.options.map(\.label).joined(separator: " · ") }
        }
        let shown = String((body.isEmpty ? sessionTitle : body).prefix(maxBodyChars))

        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = sessionTitle
        content.body = shown
        content.sound = .default
        content.threadIdentifier = roomId
        content.interruptionLevel = .active
        var info: [String: Any] = [keyRoomId: roomId, keyReqId: NSNumber(value: request.reqId)]
        if request.isApproval, request.approveOnceLabel != nil || request.denyLabel != nil {
            content.categoryIdentifier = approvalCategory(approve: request.approveOnceLabel, deny: request.denyLabel)
            if let approve = request.approveOnceLabel { info[keyApproveLabel] = approve }
            if let deny = request.denyLabel { info[keyDenyLabel] = deny }
        } else {
            content.categoryIdentifier = categoryNeedsInput
        }
        content.userInfo = info
        post(id: requestId(roomId: roomId, reqId: request.reqId), content: content)
    }

    static func postTurnFinished(title: String) {
        guard AppSettings.turnFinishedNotificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = AppStrings.notifTurnFinished(title)
        content.sound = .default
        content.categoryIdentifier = categoryStatus
        post(id: idTurnDone, content: content)
    }

    static func postSessionEnded(reason: String, sessionTitle: String, silent: Bool) {
        guard AppSettings.sessionEndedNotificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = AppStrings.notifSessionEnded(reason)
        content.body = sessionTitle
        content.sound = silent ? nil : .default
        content.categoryIdentifier = categoryStatus
        content.userInfo = [keySilent: silent]
        post(id: idSessionEnded, content: content)
    }

    /// iOS-only: the background time ran out, so approvals can no longer arrive until the app is opened.
    static func postBackgroundPaused(sessionTitle: String) {
        let content = UNMutableNotificationContent()
        content.title = AppStrings.notifPausedTitle
        content.subtitle = sessionTitle
        content.body = AppStrings.notifPausedBody
        content.categoryIdentifier = categoryStatus
        content.interruptionLevel = .passive
        post(id: idBackgroundPaused, content: content)
    }

    // MARK: Cancelling

    static func cancelRequest(roomId: String, reqId: Int64) {
        let id = requestId(roomId: roomId, reqId: reqId)
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    /// Cancels every needs-input notification (their requests die with the session).
    static func cancelAllRequests() {
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix(requestPrefix) }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    static func cancelBackgroundPaused() {
        center.removeDeliveredNotifications(withIdentifiers: [idBackgroundPaused])
    }

    // MARK: Internals

    private static func post(id: String, content: UNNotificationContent) {
        // Without permission the system drops the request; nothing to check first.
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            if let error { print("Notifications: posting was refused (\(type(of: error)))") }
        }
    }

    private static func requestId(roomId: String, reqId: Int64) -> String { "\(requestPrefix)\(roomId):\(reqId)" }
}

/// Presentation and responses (tap → open the session; Approve/Deny → answer the request).
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Posted while the app was visible but not active (or the quiet "ended" notice).
        let silent = notification.request.content.userInfo[AppNotifications.keySilent] as? Bool ?? false
        completionHandler(silent ? [.list] : [.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let roomId = info[AppNotifications.keyRoomId] as? String
        let reqId = (info[AppNotifications.keyReqId] as? NSNumber)?.int64Value
        let label: String?
        switch action {
        case AppNotifications.actionApprove: label = info[AppNotifications.keyApproveLabel] as? String
        case AppNotifications.actionDeny: label = info[AppNotifications.keyDenyLabel] as? String
        default: label = nil
        }
        Task { @MainActor in
            switch action {
            case AppNotifications.actionApprove, AppNotifications.actionDeny:
                // Mirrors NotificationActionReceiver: only answer the request this notification was posted for.
                if let roomId, let reqId {
                    AppNotifications.cancelRequest(roomId: roomId, reqId: reqId)
                    if let label {
                        BackgroundKeeper.shared.holdBriefly()
                        RemoteHub.shared.respondFromNotification(roomId: roomId, reqId: reqId, label: label)
                    }
                }
            case UNNotificationDefaultActionIdentifier:
                AppModel.shared.openSession(roomId: roomId)
            default:
                break
            }
            completionHandler()
        }
    }
}

extension String {
    /// True when empty or whitespace only.
    var isWhitespaceOnly: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
