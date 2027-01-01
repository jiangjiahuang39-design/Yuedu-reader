import AVFoundation
import Foundation

/// Centralizes AVAudioSession activation off the main thread.
///
/// `setCategory`/`setActive` are synchronous and can block long enough that calling
/// them on the main thread trips Xcode's runtime "AVAudioSession Hang Risk" warning
/// (and can stall the UI). These helpers hop the blocking calls onto a shared serial
/// queue — serial so an `activate` and a following `deactivate` cannot reorder — while
/// callers keep any main-thread-only work (remote-control registration, flags) on the
/// main thread.
///
/// Use only for fire-and-forget activation where the caller does not depend on the
/// synchronous success/failure result. Paths that gate behavior on activation success
/// (e.g. TTS refusing to speak when the session can't activate) must keep their own
/// synchronous handling.
enum AudioSessionActivator {
    private static let queue = DispatchQueue(label: "com.yuedu.audio.session", qos: .userInitiated)

    /// Speech needs the activation result before starting the engine. Order it
    /// behind any previous owner's pending deactivation on the same FIFO.
    static func activateNarration() throws {
        try queue.sync {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio, options: [])
            try session.setActive(true)
        }
    }

    static func deactivateNarration(completion: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            let start = ProcessInfo.processInfo.systemUptime
            let success: Bool
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
                success = true
            } catch {
                success = false
            }
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            DispatchQueue.main.async {
                ttsLog("[TTS] session.deactivate wallMs=\(elapsed) success=\(success)")
                completion()
            }
        }
    }
    static func activate(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode = .default,
        options: AVAudioSession.CategoryOptions = []
    ) {
        queue.async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(category, mode: mode, options: options)
            try? session.setActive(true)
        }
    }

    /// Toggle activation on an already-configured session (no category change).
    static func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions = []) {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(active, options: options)
        }
    }
}
