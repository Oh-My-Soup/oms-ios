import AVFoundation
import Foundation
import OmsProtocol
import UIKit

/**
 * Keeps live sessions going after the app leaves the screen (the iOS stand-in for Android's
 * CollabService foreground service).
 *
 * iOS suspends a backgrounded app after a short grace period (~30 s), which silences its
 * WebSockets. With Settings › Stay Connected on (the default), the app plays silent audio
 * (mixed with other apps, no Now Playing entry) while at least one session is live; the audio
 * background mode keeps it running, so approvals, questions and "turn finished" still arrive as
 * notifications. The audio session stops as soon as no session is live.
 *
 * With it off (or if audio can't start), the old behavior applies: `beginBackgroundTask` buys the
 * grace period, a quiet "Connection paused" notification follows, and sessions reconnect at once
 * when the app comes back.
 */
@MainActor
final class BackgroundKeeper {
    static let shared = BackgroundKeeper()

    private var sessionTask: UIBackgroundTaskIdentifier = .invalid
    private var briefTask: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []
    private let audio = SilentAudio()

    private init() {}

    /// Starts following app lifecycle notifications. Idempotent.
    func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeeper.shared.didEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeeper.shared.willEnterForeground() }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .ended
            MainActor.assumeIsolated { if ended { BackgroundKeeper.shared.audio.restart() } }
        })
    }

    private var hasLiveSession: Bool { !RemoteHub.shared.liveSessions.isEmpty }

    /// Sessions or the setting changed: start or stop the keep-alive.
    func refresh() {
        if hasLiveSession && AppSettings.shared.stayConnected {
            audio.start()
        } else {
            audio.stop()
        }
    }

    /// A session ended or was closed.
    func sessionStopped() {
        refresh()
        if !hasLiveSession { endSessionTask() }
    }

    /// Keeps the app running for a few seconds so an answer from a notification action is sent.
    func holdBriefly() {
        endBriefTask()
        let id = UIApplication.shared.beginBackgroundTask(withName: "oms-respond") {
            MainActor.assumeIsolated { BackgroundKeeper.shared.endBriefTask() }
        }
        briefTask = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if self.briefTask == id { self.endBriefTask() }
        }
    }

    // MARK: Lifecycle

    private func didEnterBackground() {
        let live = RemoteHub.shared.liveSessions
        guard !live.isEmpty else { return }
        live.forEach { $0.notifyPending() }
        refresh()
        guard sessionTask == .invalid else { return }
        sessionTask = UIApplication.shared.beginBackgroundTask(withName: "oms-session") {
            MainActor.assumeIsolated { BackgroundKeeper.shared.expired() }
        }
    }

    private func expired() {
        // Audio keeps the app running: nothing is paused.
        if !audio.isRunning, let store = RemoteHub.shared.liveSessions.first {
            AppNotifications.postBackgroundPaused(sessionTitle: AppNotifications.sessionTitle(store.state))
        }
        endSessionTask()
    }

    private func willEnterForeground() {
        endSessionTask()
        AppNotifications.cancelBackgroundPaused()
        for store in RemoteHub.shared.liveSessions where store.session.state.connection.phase == .reconnecting {
            store.session.reconnectNow()
        }
    }

    private func endSessionTask() {
        guard sessionTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(sessionTask)
        sessionTask = .invalid
    }

    private func endBriefTask() {
        guard briefTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(briefTask)
        briefTask = .invalid
    }
}

/// A looping silent buffer on a mixable playback session.
@MainActor
private final class SilentAudio {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    var isRunning: Bool { engine?.isRunning == true }

    func start() {
        if isRunning { return }
        stop()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050) else { return }
            buffer.frameLength = buffer.frameCapacity
            if let samples = buffer.floatChannelData?[0] {
                samples.update(repeating: 0, count: Int(buffer.frameLength))
            }
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            self.engine = engine
            self.player = player
        } catch {
            print("SilentAudio: could not start (\(error.localizedDescription))")
            stop()
        }
    }

    /// After an interruption (a call, Siri) the engine stops; start it again if it was wanted.
    func restart() {
        guard engine != nil else { return }
        engine?.stop()
        engine = nil
        player = nil
        start()
    }

    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        if engine != nil {
            engine = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
