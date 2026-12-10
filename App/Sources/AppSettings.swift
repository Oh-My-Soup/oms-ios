import Foundation
import Observation
import SwiftUI
import UIKit

/// The app's appearance choice (Settings › Appearance).
enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// nil follows the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/**
 * User preferences, persisted in UserDefaults (names mirror oms's settings where one exists:
 * "Hide Thinking Blocks", "Hide Tool Activity", "Show Token Usage"). Views read
 * `AppSettings.shared` directly; Observation re-renders them when a value changes.
 *
 * Code that may run off the main actor (notification posting, haptic closures) uses the
 * `nonisolated` readers at the bottom, which read UserDefaults directly.
 */
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Key {
        static let hideThinking = "settings.hideThinking"
        static let hideToolActivity = "settings.hideToolActivity"
        static let expandToolOutput = "settings.expandToolOutput"
        static let showTokenUsage = "settings.showTokenUsage"
        static let theme = "settings.theme"
        static let notifyApprovals = "settings.notifyApprovals"
        static let notifyTurnFinished = "settings.notifyTurnFinished"
        static let notifySessionEnded = "settings.notifySessionEnded"
        static let haptics = "settings.haptics"
        static let stayConnected = "settings.stayConnected"
        static let deviceName = "settings.deviceName"
    }

    // MARK: Appearance

    /// Hide Thinking Blocks: the transcript skips the agent's reasoning blocks.
    var hideThinking: Bool { didSet { defaults.set(hideThinking, forKey: Key.hideThinking) } }
    /// Hide Tool Activity: the transcript hides tool cards (assistant messages keep a one-line count).
    var hideToolActivity: Bool { didSet { defaults.set(hideToolActivity, forKey: Key.hideToolActivity) } }
    /// Expand Tool Output: tool cards start expanded.
    var expandToolOutput: Bool { didSet { defaults.set(expandToolOutput, forKey: Key.expandToolOutput) } }
    /// Show Token Usage: the context meter in the session title.
    var showTokenUsage: Bool { didSet { defaults.set(showTokenUsage, forKey: Key.showTokenUsage) } }
    var theme: AppTheme { didSet { defaults.set(theme.rawValue, forKey: Key.theme) } }

    // MARK: Notifications

    var notifyApprovals: Bool { didSet { defaults.set(notifyApprovals, forKey: Key.notifyApprovals) } }
    var notifyTurnFinished: Bool { didSet { defaults.set(notifyTurnFinished, forKey: Key.notifyTurnFinished) } }
    var notifySessionEnded: Bool { didSet { defaults.set(notifySessionEnded, forKey: Key.notifySessionEnded) } }

    // MARK: Haptics

    var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    /// Keep live sessions connected in the background (silent audio keep-alive).
    var stayConnected: Bool {
        didSet {
            defaults.set(stayConnected, forKey: Key.stayConnected)
            BackgroundKeeper.shared.refresh()
        }
    }

    // MARK: Device

    /// Name shown to the host; empty uses the device's name.
    var deviceName: String { didSet { defaults.set(deviceName, forKey: Key.deviceName) } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hideThinking = AppSettings.bool(Key.hideThinking, default: false, in: defaults)
        hideToolActivity = AppSettings.bool(Key.hideToolActivity, default: false, in: defaults)
        expandToolOutput = AppSettings.bool(Key.expandToolOutput, default: false, in: defaults)
        showTokenUsage = AppSettings.bool(Key.showTokenUsage, default: true, in: defaults)
        theme = defaults.string(forKey: Key.theme).flatMap(AppTheme.init(rawValue:)) ?? .system
        notifyApprovals = AppSettings.bool(Key.notifyApprovals, default: true, in: defaults)
        notifyTurnFinished = AppSettings.bool(Key.notifyTurnFinished, default: true, in: defaults)
        notifySessionEnded = AppSettings.bool(Key.notifySessionEnded, default: true, in: defaults)
        haptics = AppSettings.bool(Key.haptics, default: true, in: defaults)
        stayConnected = AppSettings.bool(Key.stayConnected, default: true, in: defaults)
        deviceName = defaults.string(forKey: Key.deviceName) ?? ""
    }

    /// The name sent to the host when joining a session.
    var resolvedDeviceName: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? UIDevice.current.name : trimmed
    }

    // MARK: Thread-safe readers

    nonisolated static func bool(_ key: String, default value: Bool, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? value
    }

    nonisolated static var hapticsEnabled: Bool { bool(Key.haptics, default: true) }
    nonisolated static var approvalsNotificationsEnabled: Bool { bool(Key.notifyApprovals, default: true) }
    nonisolated static var turnFinishedNotificationsEnabled: Bool { bool(Key.notifyTurnFinished, default: true) }
    nonisolated static var sessionEndedNotificationsEnabled: Bool { bool(Key.notifySessionEnded, default: true) }
}

/// Launch arguments CI uses for screenshots (`-OmsOpenDemo YES`, `-OmsOpenSettings YES`). They live in
/// UserDefaults' argument domain, so nothing is persisted.
@MainActor
enum LaunchSwitches {
    static let openDemo = UserDefaults.standard.bool(forKey: "OmsOpenDemo")
    /// `-OmsDemoHosts YES`: Home shows sample hosts (CI screenshots).
    static let demoHosts = UserDefaults.standard.bool(forKey: "OmsDemoHosts")
    private static var openSettingsPending = UserDefaults.standard.bool(forKey: "OmsOpenSettings")

    /// `-OmsDemoSheet models|agents|commands|question`: the demo opens that sheet (CI screenshots).
    static let demoSheet = UserDefaults.standard.string(forKey: "OmsDemoSheet")
    private static var demoSheetPending = demoSheet

    /// The demo sheet to open, once.
    static func consumeDemoSheet() -> String? {
        defer { demoSheetPending = nil }
        return demoSheetPending
    }

    /// True once (the first time it is asked) when the app was launched with `-OmsOpenSettings YES`.
    static func consumeOpenSettings() -> Bool {
        defer { openSettingsPending = false }
        return openSettingsPending
    }
}

extension View {
    /// `.sensoryFeedback` that respects Settings › Haptics.
    func appHaptic<T: Equatable>(_ feedback: SensoryFeedback, trigger: T) -> some View {
        sensoryFeedback(trigger: trigger) { _, _ in
            AppSettings.hapticsEnabled ? feedback : nil
        }
    }

    /// `.sensoryFeedback` with a per-change choice that respects Settings › Haptics.
    func appHaptic<T: Equatable>(trigger: T, _ feedback: @escaping (T, T) -> SensoryFeedback?) -> some View {
        sensoryFeedback(trigger: trigger) { old, new in
            AppSettings.hapticsEnabled ? feedback(old, new) : nil
        }
    }
}
