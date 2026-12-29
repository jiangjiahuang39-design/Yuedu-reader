import Combine
import UIKit

/// 閱讀設定 › 自動接續閱讀: a cold launch goes straight back into the last book read.
///
/// The last book is recorded when its reader appears and kept even if the user returns
/// to the bookshelf before closing the app. A separate `attemptingLaunchKey` flag guards
/// against crash loops: if a launch triggered auto-resume and the process died before
/// either closing the reader cleanly or leaving the foreground, the next launch skips
/// auto-resume once.
///
/// Kept on this device only (`UserDefaults`): what another device was reading says nothing
/// about what this one was showing.
@MainActor
final class AutoResumeReading: ObservableObject {
    static let shared = AutoResumeReading()

    /// The reader a launch asks for. When the bookshelf (`HomeView`) is active, it consumes
    /// this request and opens the book through its native `coordinator.open` transition.
    @Published private(set) var request: SharedImportQueueDrainer.ReaderRequest?

    /// Fallback request for `ImportedBookPresentation` when no bookshelf handler is mounted.
    @Published private(set) var fallbackRequest: SharedImportQueueDrainer.ReaderRequest?

    private static let bookKey = "yd_auto_resume_reading_book"
    private static let attemptingLaunchKey = "yd_auto_resume_attempting_launch"
    private let defaults: UserDefaults
    /// Readers on screen, the one opened last at the end: one can be shown above another
    /// (a file handed to the app while a book is open), and closing it leaves the other.
    private var readersOnScreen: [UUID] = []
    private var isShelfHandlerActive = false
    private var handledLaunch = false
    private var leaveObservers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard, notificationCenter: NotificationCenter? = .default) {
        self.defaults = defaults
        guard let notificationCenter else { return }
        // Resigning active as well as entering the background: an app flicked away in the
        // app switcher, or killed right after Home, is gone before the second one arrives
        // (simulator, 2026-11-21: terminated straight after Home, nothing had been written).
        leaveObservers = [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification].map {
            notificationCenter.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appLeftForeground() }
            }
        }
    }

    func setShelfHandlerActive(_ active: Bool) {
        isShelfHandlerActive = active
    }

    /// A reader is on screen (`BookReaderView`), whichever page opened it.
    func readerAppeared(bookID: UUID) {
        readersOnScreen.removeAll { $0 == bookID }
        readersOnScreen.append(bookID)
        defaults.set(bookID.uuidString, forKey: Self.bookKey)
    }

    /// That reader left the screen: closed, or covered by a page pushed above it.
    func readerDisappeared(bookID: UUID) {
        readersOnScreen.removeAll { $0 == bookID }
        // Returning safely to the bookshelf means the resumed book did not crash on open.
        if readersOnScreen.isEmpty {
            defaults.removeObject(forKey: Self.attemptingLaunchKey)
        }
    }

    func appLeftForeground() {
        let frontmost = readersOnScreen.last
        defaults.removeObject(forKey: Self.attemptingLaunchKey)
        if let frontmost {
            defaults.set(frontmost.uuidString, forKey: Self.bookKey)
            AppLogger.info("⟐ autoResume: left the foreground, reader on screen=\(frontmost.uuidString)")
        } else {
            let kept = defaults.string(forKey: Self.bookKey) ?? "none"
            AppLogger.info("⟐ autoResume: left the foreground, reader on screen=none (keeping last book=\(kept))")
        }
    }

    /// Once per process, when the launch has nothing left to show first.
    func resumeAtLaunch(isEnabled: Bool, bookExists: (UUID) -> Bool) {
        guard !handledLaunch else { return }
        handledLaunch = true
        let crashedLastResume = defaults.bool(forKey: Self.attemptingLaunchKey)
        defaults.removeObject(forKey: Self.attemptingLaunchKey)
        let stored = defaults.string(forKey: Self.bookKey).flatMap(UUID.init(uuidString:))
        AppLogger.info("⟐ autoResume: launch, enabled=\(isEnabled) book=\(stored?.uuidString ?? "none") crashedLastResume=\(crashedLastResume)")
        if crashedLastResume {
            AppLogger.info("⟐ autoResume: skipping resume after previous incomplete auto-resume launch")
            return
        }
        guard isEnabled, let stored else { return }
        guard bookExists(stored) else {
            defaults.removeObject(forKey: Self.bookKey)
            AppLogger.info("⟐ autoResume: book \(stored) is no longer in the library; staying on the launch screen")
            return
        }
        defaults.set(true, forKey: Self.attemptingLaunchKey)
        AppLogger.info("⟐ autoResume: reopening book \(stored) shelfActive=\(isShelfHandlerActive)")
        let req = SharedImportQueueDrainer.ReaderRequest(bookID: stored)
        request = req
        if !isShelfHandlerActive {
            fallbackRequest = req
        }
    }

    func didPresent(requestID: UUID) {
        if request?.id == requestID { request = nil }
        if fallbackRequest?.id == requestID { fallbackRequest = nil }
    }

    /// Something else opened a reader first (a file handed to the app at launch).
    func cancel() {
        request = nil
        fallbackRequest = nil
        defaults.removeObject(forKey: Self.attemptingLaunchKey)
    }
}
