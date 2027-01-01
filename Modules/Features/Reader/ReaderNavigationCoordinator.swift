import Combine
import Foundation
import SwiftUI
import UIKit

/// A shelf tap is not a staged push. Only a committed pop can release it.
@MainActor
struct ShelfReturnSlot {
    private var action: (@MainActor () -> Void)?
    private(set) var committed = false

    mutating func queue(_ action: @escaping @MainActor () -> Void) {
        discard("superseded")
        self.action = action
        AppLogger.info("⟐ shelfReturn queued reason=pop")
    }

    mutating func finish(completed: Bool) {
        if !completed { discard("cancelled") }
        else { committed = action != nil }
    }

    mutating func take() -> (@MainActor () -> Void)? {
        guard committed else { return nil }
        defer { action = nil; committed = false }
        return action
    }

    mutating func discard(_ reason: String) {
        guard action != nil else { return }
        action = nil
        committed = false
        AppLogger.info("⟐ shelfReturn discarded reason=\(reason)")
    }
}

@MainActor
final class ShelfOpenTrace {
    private let start = SourcePerfTrace.now
    private let id = String(UUID().uuidString.prefix(8))
    private var seen = Set<String>()

    static func begin() -> ShelfOpenTrace? {
        #if DEBUG && READER_PERF_TRACE
        guard !UserDefaults.standard.bool(forKey: "DisableShelfOpenTrace") else { return nil }
        let trace = ShelfOpenTrace()
        trace.mark("tap")
        return trace
        #else
        return nil
        #endif
    }

    /// Flush after sampling so logging does not stretch the next frame.
    func recordGap(index: Int, offset: TimeInterval, duration: TimeInterval, budget: TimeInterval) {
        let timing = String(format: "atMs=%.2f gapMs=%.2f budgetMs=%.2f",
                            offset * 1000, duration * 1000, budget * 1000)
        SourcePerfTrace.event("shelf.callbackGap", "req=\(id) index=\(index) \(timing)")
    }
    func recordDeadline(lateMs: String, fraction: String, callbacks: Int) {
        SourcePerfTrace.event("shelf.animationDeadline",
                              "req=\(id) lateMs=\(lateMs) fraction=\(fraction) callbacks=\(callbacks)")
    }
    func hasMarked(_ stage: String) -> Bool { seen.contains(stage) }
    func mark(_ stage: String, since: SourcePerfTrace.CPUStart? = nil) {
        guard seen.insert(stage).inserted else { return }
        let now = SourcePerfTrace.now
        var detail = "req=\(id) tapMs=\(Int((now - start) * 1000))"
        if let since {
            detail += " wallMs=\(Int((now - since.wall) * 1000)) cpuMs=\(Int((SourcePerfTrace.threadCPU - since.cpu) * 1000))"
        }
        SourcePerfTrace.event("shelf.\(stage)", detail)
    }
}

// MARK: - ReaderNavigationCoordinator
//
// Owns reader push/pop requests, the directly-pushed UIKit destination, and
// source-card metadata for the active book. HomeView supplies a destination
// factory; this coordinator waits for the shelf navigation controller and then
// asks `ReaderNavigationTransitionDriver` to atomically own the push.
//
// The coordinator holds no strong reference cycle among the navigation
// controller, hosting controller, source view, or animator. Source providers
// are expected to capture weakly; `clearSource()` is idempotent and safe to
// call on both successful completion and cancellation.

@MainActor
final class ReaderNavigationCoordinator: ObservableObject {
    /// Retained identity for the reader destination. It stays non-nil through
    /// the closing animation so the animator and reader session keep the same
    /// book on an interactive cancel.
    @Published private(set) var readerBookID: UUID?

    /// Presentation state becomes true only after a UIKit push starts. During
    /// a pop it remains true until UIKit confirms completion.
    @Published private(set) var isReaderPresented = false

    /// The transition source recorded for the active book. Opens without live
    /// geometry retain a centered fallback source instead of losing the custom
    /// animator entirely.
    private(set) var source: ReaderTransitionSource?

    /// True from the moment a reader push is handed to UIKit until that
    /// transition commits. The card animation itself runs on the render server
    /// and no longer needs the main thread, but anything the reader commits
    /// while it is in flight lands in the same render pass — a chapter
    /// pagination or a cover decode there shows up as a dropped transition
    /// frame. Work that the first visible page does not depend on waits on
    /// `awaitOpeningTransitionEnd()` instead of racing the animation.
    ///
    /// Deliberately **not** `@Published`: publishing it would invalidate the
    /// reader's SwiftUI body at the exact moment the transition starts, which
    /// is precisely the kind of commit this gate exists to keep out of the
    /// animation.
    private(set) var isOpeningTransitionActive = false
    // Stable for this reader, including after the placeholder is consumed.
    private(set) var usesCoverFirst = false

    /// Continuations parked in `awaitOpeningTransitionEnd()`. MainActor-isolated
    /// like the rest of this type, so appending and resuming never race.
    private var openingTransitionWaiters: [CheckedContinuation<Void, Never>] = []

    private var isReaderContentReady = false
    private var openingCoverRevealWindow: TimeInterval = 0.24
    /// Snapshot readiness when the animation starts, before any deferred page mount.
    private(set) var openingStartedWithoutContent = false
    /// Earliest mount time, not a deadline: the page still has to be ready.
    private var openingContentSwapDelay: TimeInterval = 0.24
    /// Set when the held first page was released before the transition ended.
    private(set) var isOpeningContentReleasedEarly = false

    /// Remaining seconds until the early swap point; 0 once reached.
    var remainingOpeningContentSwapDelay: TimeInterval {
        guard let startedAt = openingAnimationStartedAt else { return 0 }
        return max(0, openingContentSwapDelay - (ProcessInfo.processInfo.systemUptime - startedAt))
    }

    func releaseOpeningContentEarly() {
        guard isOpeningTransitionActive, openingStartedWithoutContent else { return }
        if !isOpeningContentReleasedEarly { frames.release = SourcePerfTrace.now }
        isOpeningContentReleasedEarly = true
    }
    private var openingAnimationStartedAt: TimeInterval?

    /// Estimated time until the cover reveals the page, or zero outside a deferred open.
    var remainingOpeningCoverRevealDelay: TimeInterval {
        guard isOpeningTransitionActive, openingStartedWithoutContent, let startedAt = openingAnimationStartedAt else {
            return 0
        }
        return max(0, openingCoverRevealWindow - (ProcessInfo.processInfo.systemUptime - startedAt))
    }

    /// True only after the opening cover has flipped far enough (~240ms) to expose
    /// the inner reading page. Before that, swapping in real content stays hidden
    /// behind the cover and avoids both a visible flash and a full-transition hold.
    var isOpeningInnerPageExposed: Bool {
        guard isOpeningTransitionActive, openingStartedWithoutContent else { return false }
        return remainingOpeningCoverRevealDelay <= 0
    }

    /// Start timestamp of the in-flight opening transition, for the `⏱
    /// reader.open.transition` span. A measured duration far above the nominal
    /// animation length is the signal that the main thread was blocked during
    /// the open, since the completion callback that ends it is main-thread.
    private var openingTransitionStart: TimeInterval?

    /// Display-link callback gaps measure main-thread responsiveness. Core Animation
    /// may continue presenting the cover while the main thread is busy.
    private var openingStallLink: CADisplayLink?
    struct OpeningFrames {
        var last: TimeInterval
        var release: TimeInterval?
        var positioned: TimeInterval?
        var finish: TimeInterval?
        var stalls = 0
        var mountStalls = 0
        var worst: TimeInterval = 0
        var worstAt: TimeInterval = 0
        var lost: TimeInterval = 0
        var firstCallback: TimeInterval?
        var mountReturned: SourcePerfTrace.CPUStart?
        var gaps: [(start: TimeInterval, duration: TimeInterval, budget: TimeInterval)] = []
        var recordGaps = false
        var deadlineSample: (elapsed: TimeInterval, fraction: CGFloat?)?
        var callbacksPastDeadline = 0

        // Record once at the first display callback past nominal duration. This
        // is UIKit timeline progress, not a measurement of displayed pixels.
        mutating func sampleDeadline(elapsed: TimeInterval, duration: TimeInterval,
                                     fraction: @autoclosure () -> CGFloat?) {
            guard recordGaps, finish == nil, duration > 0, elapsed >= duration else { return }
            callbacksPastDeadline += 1
            if deadlineSample == nil { deadlineSample = (elapsed, fraction()) }
        }

        // Give the cover one refresh before replacing its root. If the first
        // callback itself arrives late, don't consume another frame of page prep.
        func permitsReaderMount(at now: TimeInterval, started: TimeInterval, budget: TimeInterval) -> Bool {
            let elapsed = now - started
            if elapsed >= 0.025 { return true }
            // Back-to-back callbacks can be only a few ms apart on a cold push.
            guard let firstCallback, now > firstCallback else { return false }
            return elapsed >= budget
        }
        mutating func sample(at now: TimeInterval, budget: TimeInterval) {
            guard now > last, finish == nil else { return }
            defer { last = now }
            let gap = now - last
            guard budget > 0, gap > budget * 1.5 else { return }
            if recordGaps { gaps.append((last, gap, budget)) }
            stalls += 1
            lost += gap - budget
            if let release, now > release, last < (positioned ?? now) { mountStalls += 1 }
            if gap > worst { worst = gap; worstAt = last }
        }
    }
    private var frames = OpeningFrames(last: 0)
    private var openingDuration: TimeInterval = 0
    private var openingMediaStart: CFTimeInterval = 0
    private var frameBudget: TimeInterval = 1.0 / 60

    private let transitionDriver: ReaderNavigationTransitionDriver
    var openTrace: ShelfOpenTrace? { transitionDriver.openTrace }

    func discardShelfReturn(_ reason: String) { transitionDriver.shelfReturn.discard(reason) }

    func queueDuringPop(_ replay: @escaping @MainActor (CGRect) -> Void) -> Bool {
        guard let target = transitionDriver.popTarget else { return false }
        transitionDriver.shelfReturn.queue { [weak self, weak target] in
            guard let self, let target, let nav = self.transitionDriver.navigationController,
                  nav.topViewController === target, nav.visibleViewController === target,
                  let window = target.viewIfLoaded?.window, window.isKeyWindow,
                  window.windowScene?.activationState == .foregroundActive,
                  !self.transitionDriver.isTransitionActive,
                  !self.shouldIgnoreOpenRequest() else {
                AppLogger.info("⟐ shelfReturn discarded reason=notVisibleOrBusy")
                return
            }
            replay(window.bounds)
        }
        return true
    }

    private var navigationAttachmentOwner: UUID?
    private var pendingNavigationDetach: Task<Void, Never>?
    private var pendingDestinationFactory: (@MainActor () -> UIViewController)?
    private var pendingDestinationViewController: UIViewController?
    /// The reader controller currently pushed (or being pushed). Held weakly so
    /// that if some agent other than this coordinator removes it from the stack
    /// — SwiftUI reconciling its `NavigationStack`, a system back-gesture — we
    /// can notice on the next settle and reset instead of locking the shelf.
    private weak var presentedReaderController: UIViewController?
    private var pendingOpenCompletion: (@MainActor () -> Void)?
    private var pendingPushRetryTask: Task<Void, Never>?
    private var presentedDetailController: UIViewController?
    private var detailReturnCompletion: (() -> Void)?
    private var afterDetailReturn: (() -> Void)?
    private var readerClosedCompletion: (() -> Void)?
    /// The reader's own goodbye (its source's `endRead`), registered by the reader on screen.
    /// Run from `notifyReaderClosed`, which every way out — the close button, a swipe back,
    /// UIKit removing the controller — passes through, unlike the reader's close button.
    var readerClosingHandler: (() -> Void)?

    private var pendingCloseAfterPush = false
    private var isProgrammaticPopPending = false

    init() {
        let driver = ReaderNavigationTransitionDriver()
        transitionDriver = driver
        driver.sourceProvider = { [weak self] in
            guard let self, let bookID = self.readerBookID else { return nil }
            return self.source ?? ReaderTransitionSource.fallback(bookID: bookID)
        }
        driver.readerIsPresented = { [weak self] in self?.isReaderPresented == true }
        driver.readerIsTopmost = { [weak self] in
            guard let self, let reader = self.presentedReaderController else { return false }
            return self.transitionDriver.navigationController?.topViewController === reader
        }
        driver.onOpeningStart = { [weak self] duration in self?.startOpeningAnimation(duration: duration) }
        driver.onOpeningFinish = { [weak self] in self?.finishOpeningAnimation() }
        driver.onInteractivePopCompleted = { [weak self] in
            self?.completeInteractivePop()
        }
        driver.onPopTransitionCompleted = { [weak self] completed in
            self?.completeProgrammaticPop(completed: completed)
        }
        driver.onPushTransitionCompleted = { [weak self] completed in
            self?.completePushTransition(completed: completed)
        }
        driver.onNavigationTransitionSettled = { [weak self] in
            self?.navigationTransitionDidSettle()
        }
    }

    func bindLeftEdgeDrawer(
        isBlocked: @escaping () -> Bool,
        onGesture: @escaping (ReaderNavigationTransitionDriver.LeftEdgeDrawerGesturePhase) -> Void
    ) {
        transitionDriver.isLeftEdgeDrawerBlocked = isBlocked
        transitionDriver.onLeftEdgeDrawerGesture = onGesture
    }

    func unbindLeftEdgeDrawer() {
        transitionDriver.onLeftEdgeDrawerGesture = nil
        transitionDriver.isLeftEdgeDrawerBlocked = { false }
    }

    // MARK: Open / close

    /// Record an open-book request. `source` carries the card geometry the
    /// animator should expand from; pass nil for entry points that have no
    /// visible source card (the animator falls back to a centered transition).
    func open(
        bookID: UUID,
        source: ReaderTransitionSource? = nil,
        trace: ShelfOpenTrace? = nil,
        destination: @escaping @MainActor () -> UIViewController,
        onTransitionCompleted: (@MainActor () -> Void)? = nil,
        onReaderClosed: (() -> Void)? = nil
    ) {
        AppLogger.info("⟐ coordinator.open bookID=\(bookID) hasSource=\(source != nil) readerBookID=\(String(describing: readerBookID)) isReaderPresented=\(isReaderPresented)")

        // Same book double-tap while push still in flight: update source
        // geometry so animation still reflects live card position.
        if readerBookID == bookID, transitionDriver.isPushTransitionInFlight {
            if let source {
                self.source = source
            }
            AppLogger.info("⟐ coordinator.open: same-book in-flight push, updated source")
            return
        }

        // Reader already on screen: ignore second tap. User can swipe to
        // close and tap again. Different-book taps during push animation
        // are also harmless — the push resolves and the next tap will
        // succeed. Calling close() here while isReaderPresented is true
        // but push hasn't settled triggers a pop in the middle of a push
        // transition, which corrupts UIKit state and causes the "flash
        // back to shelf and lock up" symptom.
        if isReaderPresented {
            AppLogger.info("⟐ coordinator.open: reader already presented, ignoring tap")
            return
        }

        guard readerBookID == nil else {
            AppLogger.info("⟐ coordinator.open REJECTED: another book pending existingBookID=\(String(describing: readerBookID))")
            return
        }

        discardShelfReturn("newOpen")
        usesCoverFirst = false
        transitionDriver.openTrace = trace
        trace?.mark("accepted")
        pendingCloseAfterPush = false
        isProgrammaticPopPending = false
        frames = OpeningFrames(last: 0)
        isReaderContentReady = false
        openingStartedWithoutContent = false
        isOpeningContentReleasedEarly = false
        openingAnimationStartedAt = nil
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        pendingOpenCompletion = onTransitionCompleted
        readerClosedCompletion = onReaderClosed
        self.source = source ?? ReaderTransitionSource.fallback(bookID: bookID)
        self.readerBookID = bookID
        pendingDestinationFactory = destination
        pendingDestinationViewController = nil
        beginPendingPushIfPossible()
    }

    private func beginPendingPushIfPossible(allowDeferredRetry: Bool = true) {
        guard pendingDestinationFactory != nil || pendingDestinationViewController != nil else {
            AppLogger.info("⟐ coordinator.beginPendingPush nothing pending")
            return
        }
        guard transitionDriver.canStartNavigationTransition else {
            AppLogger.info("⟐ coordinator.beginPendingPush can't start now (transition busy) allowDeferredRetry=\(allowDeferredRetry)")
            if allowDeferredRetry { schedulePendingPushRetry() }
            return
        }

        let destination: UIViewController
        if let pendingDestinationViewController {
            destination = pendingDestinationViewController
        } else {
            guard let factory = pendingDestinationFactory else { return }
            pendingDestinationFactory = nil
            let start = openTrace.map { _ in SourcePerfTrace.cpuStart() }
            destination = factory()
            openTrace?.mark("container", since: start)
            pendingDestinationViewController = destination
        }

        // Set this before calling UIKit because a non-animated test/fallback
        // transaction may synchronously deliver `didShow` from inside push.
        isReaderPresented = true
        openTrace?.mark("push")
        if let host = destination as? ReaderHostingController {
            usesCoverFirst = host.hasDeferredReader
            openTrace?.mark(usesCoverFirst ? "coverFirst" : "standardOpen")
        }
        guard transitionDriver.startPush(destination) else {
            AppLogger.info("⟐ coordinator.beginPendingPush startPush refused; will retry=\(allowDeferredRetry)")
            isReaderPresented = false
            if allowDeferredRetry { schedulePendingPushRetry() }
            return
        }
        AppLogger.info("⟐ coordinator.beginPendingPush startPush accepted")
        SourcePerfTrace.event("push.accepted", "bookID=\(readerBookID?.uuidString ?? "unknown")")
        openingTransitionStart = ProcessInfo.processInfo.systemUptime
        isOpeningTransitionActive = true
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        pendingDestinationViewController = nil
        presentedReaderController = destination
    }

    /// Suspends until the opening transition has committed. Returns immediately
    /// when nothing is in flight, so modal entry points (which have no
    /// coordinator at all) and work started on a settled reader are never
    /// delayed. Awaits the published state rather than a timer — the signal is
    /// UIKit's own transition completion.
    /// Returns whether it actually had to wait, so callers can log the
    /// difference between "the gate was already open" and "this never ran at
    /// all" — two states that look identical when only real waits are traced.
    @discardableResult
    func awaitOpeningTransitionEnd() async -> Bool {
        // The guard and the append both run synchronously on the main actor, so
        // a transition cannot finish between them and strand this waiter.
        guard isOpeningTransitionActive else { return false }
        await withCheckedContinuation { continuation in
            openingTransitionWaiters.append(continuation)
        }
        return true
    }

    func signalReaderContentReady() {
        isReaderContentReady = true
    }

    func recordOpeningPagePosition() {
        guard frames.release != nil, frames.positioned == nil, frames.finish == nil else { return }
        frames.positioned = SourcePerfTrace.now
    }

    func startOpeningAnimation(duration: TimeInterval = DSAnimation.readerBookOpeningDuration) {
        guard openingAnimationStartedAt == nil else { return }
        let now = SourcePerfTrace.now
        openingAnimationStartedAt = now
        openingStartedWithoutContent = !isReaderContentReady
        let reduced = UIAccessibility.isReduceMotionEnabled
        openingCoverRevealWindow = reduced ? 0.24 : DSAnimation.readerBookRevealDelay
        openingContentSwapDelay = reduced ? 0.24 : DSAnimation.readerBookPageMountDelay
        frames = OpeningFrames(last: now)
        openingDuration = duration
        openingMediaStart = CACurrentMediaTime()
        frames.recordGaps = openTrace != nil
        let link = CADisplayLink(target: self, selector: #selector(sampleOpeningStall(_:)))
        frameBudget = 1.0 / Double(max(1, UIScreen.main.maximumFramesPerSecond))
        link.add(to: .main, forMode: .common)
        openingStallLink = link
    }

    @objc private func sampleOpeningStall(_ link: CADisplayLink) {
        guard link === openingStallLink else { return }
        let now = SourcePerfTrace.now
        let interval = link.targetTimestamp - link.timestamp
        if interval > 0 { frameBudget = interval }
        frames.sample(at: now, budget: frameBudget)
        if frames.recordGaps, let origin = openingAnimationStartedAt {
            let driver = transitionDriver
            frames.sampleDeadline(elapsed: now - origin, duration: openingDuration,
                                  fraction: driver.openingFraction)
        }
        if let returned = frames.mountReturned {
            frames.mountReturned = nil
            openTrace?.mark("readerNextDisplayCallback", since: returned)
        }
        if frames.firstCallback == nil {
            frames.firstCallback = now
            openTrace?.mark("firstDisplayCallback")
        }
        // A newly registered link can report a refresh predating the CA commit.
        // Wait for a subsequent refresh and keep the same destination throughout.
        guard link.timestamp > openingMediaStart, isOpeningTransitionActive,
              let started = openingAnimationStartedAt,
              frames.permitsReaderMount(at: now, started: started, budget: frameBudget),
              !pendingCloseAfterPush, let host = presentedReaderController as? ReaderHostingController,
              host.hasDeferredReader, host.navigationController?.topViewController === host,
              host.transitionCoordinator?.isCancelled != true else { return }
        host.mountDeferredReader(trace: openTrace)
        frames.mountReturned = openTrace.map { _ in SourcePerfTrace.cpuStart() }
    }

    func finishOpeningAnimation() {
        guard openingStallLink != nil else { return }
        let now = SourcePerfTrace.now
        frames.sample(at: now, budget: frameBudget)
        frames.finish = now
        openingStallLink?.invalidate()
        openingStallLink = nil
        openTrace?.mark("animationFinish")
    }

    /// Clears the opening gate, closes its span, and releases every waiter.
    /// Idempotent, and reached from every path that ends a push — the normal
    /// completion, the driver's watchdog rollback, and the external-detach
    /// self-heal — so a waiter can never be left parked forever.
    private func endOpeningTransition(committed: Bool) {
        openingStallLink?.invalidate()
        openingStallLink = nil
        if let start = openingTransitionStart {
            let ms = { (seconds: CFTimeInterval) in String(format: "%.0f", seconds * 1000) }
            let animation = openingAnimationStartedAt
            let startup = animation.map { ms(max(0, $0 - start)) + "ms" } ?? "na"
            let offset = max(0, frames.worstAt - (animation ?? start))
            let cleanup = frames.finish.map { ms(SourcePerfTrace.now - $0) + "ms" } ?? "na"
            let mount = frames.release.flatMap { release in
                frames.positioned.map { ms($0 - release) + "ms" }
            } ?? "na"
            let first = animation.flatMap { origin in
                frames.firstCallback.map { ms($0 - origin) + "ms" }
            } ?? "na"
            let actual = animation.flatMap { origin in frames.finish.map { $0 - origin } }
            let delta = actual.map { ms($0 - openingDuration) + "ms" } ?? "na"
            if let animation, let trace = openTrace {
                if let sample = frames.deadlineSample {
                    let fraction = sample.fraction.map { String(format: "%.3f", Double($0)) } ?? "na"
                    trace.recordDeadline(lateMs: ms(sample.elapsed - openingDuration),
                                         fraction: fraction, callbacks: frames.callbacksPastDeadline)
                }
                for (index, gap) in frames.gaps.enumerated() {
                    trace.recordGap(index: index, offset: gap.start - animation,
                                    duration: gap.duration, budget: gap.budget)
                }
            }
            SourcePerfTrace.record(
                "reader.open.transition",
                "committed=\(committed) pushToAnimation=\(startup) "
                + "firstCallback=\(first) expected=\(ms(openingDuration))ms finishDelta=\(delta) "
                + "stalls=\(frames.stalls) mountStalls=\(frames.mountStalls) "
                + "worst=\(ms(frames.worst))ms@\(ms(offset))ms "
                + "lost=\(ms(frames.lost))ms releaseToPosition=\(mount) cleanup=\(cleanup)",
                since: start
            )
            openingTransitionStart = nil
        }
        isOpeningTransitionActive = false
        openingAnimationStartedAt = nil

        guard !openingTransitionWaiters.isEmpty else { return }
        let waiters = openingTransitionWaiters
        openingTransitionWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func schedulePendingPushRetry() {
        guard pendingPushRetryTask == nil else { return }
        // Only a system-owned transition (UIKit's coordinator lingering after
        // a pop) needs an armed wait: its end is observable through its own
        // completion callback. When the blocker is this driver's own
        // operation, `finishTransition` → `navigationTransitionDidSettle`
        // re-arms the pending push, so arming here would just spin.
        guard transitionDriver.hasBlockingSystemTransition else { return }
        pendingPushRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Await the real end-of-transition signal. The single-yield retry
            // this replaces could resume before UIKit released the
            // coordinator, burning the only attempt and stranding the staged
            // open forever (shelf ignores every later tap).
            await self.transitionDriver.waitForBlockingSystemTransitionEnd()
            // One scheduling hop: UIKit releases `transitionCoordinator`
            // after the completion callback returns, not inside it.
            await Task.yield()
            guard !Task.isCancelled else { return }
            self.pendingPushRetryTask = nil
            self.beginPendingPushIfPossible(allowDeferredRetry: true)
        }
    }

    /// UIKit can keep its transition coordinator alive through the completion
    /// callback's current run loop. Retrying from this settled-state event
    /// lets a shelf tap made immediately after pop reuse the queued reader.
    func navigationTransitionDidSettle() {
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        reconcileDetailIfDetached()
        reconcileIfReaderDetached()
        beginPendingPushIfPossible()
        let replay = transitionDriver.shelfReturn.take()
        replay?()
    }

    /// Reset reader state when the pushed reader controller has left the
    /// navigation stack without this coordinator driving the pop. SwiftUI can
    /// reconcile the directly-pushed controller off its `NavigationStack` (most
    /// visibly during an impatient double-tap open), and a system back-gesture
    /// would do the same. When that happens no `completeInteractivePop` /
    /// `completeProgrammaticPop` ever fires, so without this the coordinator
    /// stays convinced a reader is presented and refuses every future open.
    /// Guarded to run only while the stack is idle so it never races a real
    /// transition that is still mid-flight.
    private func reconcileIfReaderDetached() {
        guard isReaderPresented,
              pendingDestinationFactory == nil,
              pendingDestinationViewController == nil,
              !transitionDriver.isTransitionActive,
              !isProgrammaticPopPending,
              !transitionDriver.isInteractivePopInFlight
        else { return }
        // UIKit on iOS 17 can release an externally removed controller before
        // didShow. A cleared weak reference also means the reader has left;
        // requiring a live controller would strand its session forever.
        if let reader = presentedReaderController, transitionDriver.stackContains(reader) {
            return
        }

        AppLogger.info("⟐ coordinator reconcile: reader controller popped externally; resetting state")
        endOpeningTransition(committed: false)
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        pendingCloseAfterPush = false
        isProgrammaticPopPending = false
        isReaderPresented = false
        readerBookID = nil
        source = nil
        presentedReaderController = nil
        pendingDestinationFactory = nil
        pendingDestinationViewController = nil
        notifyReaderClosed()
    }

    /// 換源 put another version of the work in the reader (`BookReaderView`). The card it opened
    /// from was the old version's and has left the shelf, so its geometry no longer resolves and
    /// closing centres the card (`ReaderTransitionSource.resolvedFrame`).
    func readerDidSwitchVersion(to bookID: UUID) {
        guard readerBookID != nil else { return }
        readerBookID = bookID
    }

    /// Pop the directly-owned reader. State is cleared only after UIKit says
    /// the pop committed; a rejected or cancelled pop keeps the same reader.
    func close() {
        guard !transitionDriver.isInteractivePopInFlight else { return }
        guard isReaderPresented else { return }
        guard !isProgrammaticPopPending else { return }
        if presentedDetailController != nil {
            returnFromDetail { [weak self] in self?.close() }
            return
        }

        if transitionDriver.isPushTransitionInFlight {
            pendingCloseAfterPush = true
            return
        }

        isProgrammaticPopPending = true
        guard transitionDriver.startProgrammaticPop() else {
            isProgrammaticPopPending = false
            return
        }
    }

    /// A single native detail page may cover the retained reader. In particular,
    /// do not push it through ReaderView's inner SwiftUI NavigationStack: that
    /// can reconcile the UIKit-owned reader out of its parent stack.
    @discardableResult
    func showDetail(
        _ detail: UIViewController,
        onReturn: @escaping () -> Void = {}
    ) -> Bool {
        guard isReaderPresented, presentedDetailController == nil,
              let reader = presentedReaderController else { return false }
        presentedDetailController = detail
        detailReturnCompletion = onReturn
        guard transitionDriver.pushDetail(detail, above: reader) else {
            presentedDetailController = nil
            detailReturnCompletion = nil
            return false
        }
        return true
    }

    @discardableResult
    func returnFromDetail(afterReturn: (() -> Void)? = nil) -> Bool {
        guard let detail = presentedDetailController,
              let reader = presentedReaderController else { return false }
        self.afterDetailReturn = afterReturn
        guard transitionDriver.popDetail(detail, returningTo: reader) else {
            self.afterDetailReturn = nil
            return false
        }
        return true
    }

    var isShowingDetail: Bool { presentedDetailController != nil }

    /// The reader's chrome went up or down. Its hosting controller sets the shared
    /// navigation bar from this each time the reader appears again.
    func readerChromeVisibilityDidChange(_ visible: Bool) {
        (presentedReaderController as? ReaderHostingController)?.showsReaderChrome = visible
    }

    private func reconcileDetailIfDetached() {
        guard !transitionDriver.isTransitionActive,
              !transitionDriver.hasBlockingSystemTransition,
              let detail = presentedDetailController,
              !transitionDriver.stackContains(detail) else { return }
        let onReturn = detailReturnCompletion
        let afterReturn = afterDetailReturn
        presentedDetailController = nil
        detailReturnCompletion = nil
        self.afterDetailReturn = nil
        onReturn?()
        afterReturn?()
    }

    private func notifyReaderClosed() {
        transitionDriver.openTrace = nil
        // Release the callbacks before invoking them: temporary-book cleanup can
        // publish shelf changes and synchronously re-enter navigation code.
        let closing = readerClosingHandler
        readerClosingHandler = nil
        closing?()
        let completion = readerClosedCompletion
        readerClosedCompletion = nil
        presentedDetailController = nil
        detailReturnCompletion = nil
        afterDetailReturn = nil
        completion?()
    }

    /// Clear only the transition source, leaving the reader mounted. Kept for
    /// explicit fallback cleanup; normal navigation retains the source until
    /// a close transition finishes so the book can fold back to its shelf.
    func clearSource() {
        source = nil
    }

    // MARK: UIKit navigation bridge

    func attach(to navigationController: UINavigationController, owner: UUID? = nil) {
        pendingNavigationDetach?.cancel()
        pendingNavigationDetach = nil
        navigationAttachmentOwner = owner
        transitionDriver.attach(to: navigationController)
        beginPendingPushIfPossible()
    }

    /// SwiftUI calls dismantle while mutating its graph. Publishing from that
    /// callback re-enters GraphHost.asyncTransaction and traps with a fatal
    /// access conflict (Crashlytics d2f57a721428ec4bc8d57431aa99d3da, including
    /// iOS 17). Schedule model cleanup outside that synchronous graph update.
    /// This is a lifecycle boundary, not a timed retry. An attachment owner
    /// prevents an old probe's teardown from clearing a replacement's reader.
    @discardableResult
    func detachNavigationController(afterDismantling owner: UUID) -> Task<Void, Never>? {
        guard navigationAttachmentOwner == owner else { return nil }
        if let pendingNavigationDetach { return pendingNavigationDetach }
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self,
                  self.navigationAttachmentOwner == owner else { return }
            self.detachNavigationController()
        }
        pendingNavigationDetach = task
        return task
    }

    func detachNavigationController() {
        pendingNavigationDetach?.cancel()
        pendingNavigationDetach = nil
        navigationAttachmentOwner = nil
        // `detach()` drops the driver's pending operation without delivering a
        // completion, so nothing else would ever reopen the gate. Release it
        // here or a parked preload leaks its continuation with the shelf.
        endOpeningTransition(committed: false)
        transitionDriver.detach()
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        if isReaderPresented { isReaderPresented = false }
        if readerBookID != nil { readerBookID = nil }
        source = nil
        presentedReaderController = nil
        pendingDestinationFactory = nil
        pendingDestinationViewController = nil
        pendingOpenCompletion = nil
        pendingCloseAfterPush = false
        isProgrammaticPopPending = false
        notifyReaderClosed()
    }

    /// EPUB metadata becomes authoritative once the publication session is
    /// loaded. Updating the retained source makes programmatic and interactive
    /// closing fold around the same physical spine as the actual book.
    func updateOpeningDirection(_ direction: ReaderBookOpeningDirection) {
        guard let current = source else { return }
        source = current.replacingDirection(direction)
    }

    private func completeInteractivePop() {
        pendingPushRetryTask?.cancel()
        pendingPushRetryTask = nil
        isProgrammaticPopPending = false
        isReaderPresented = false
        readerBookID = nil
        source = nil
        presentedReaderController = nil
        notifyReaderClosed()
    }

    private func completePushTransition(completed: Bool) {
        openTrace?.mark(completed ? "transitionEnd" : "pushCancelled")
        if completed && !pendingCloseAfterPush {
            (presentedReaderController as? ReaderHostingController)?.mountDeferredReader(trace: openTrace)
        }
        endOpeningTransition(committed: completed)
        let completion = pendingOpenCompletion
        pendingOpenCompletion = nil
        if completed { completion?() }

        if !completed {
            pendingPushRetryTask?.cancel()
            pendingPushRetryTask = nil
            isReaderPresented = false
            readerBookID = nil
            source = nil
            presentedReaderController = nil
            pendingDestinationFactory = nil
            pendingDestinationViewController = nil
            notifyReaderClosed()
        }

        if pendingCloseAfterPush {
            pendingCloseAfterPush = false
            if completed {
                let completedBookID = readerBookID
                Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self,
                          self.readerBookID == completedBookID,
                          self.isReaderPresented else { return }
                    self.close()
                }
            }
        }
    }

    private func completeProgrammaticPop(completed: Bool) {
        isProgrammaticPopPending = false
        if completed {
            pendingPushRetryTask?.cancel()
            pendingPushRetryTask = nil
            isReaderPresented = false
            readerBookID = nil
            source = nil
            presentedReaderController = nil
            notifyReaderClosed()
        }
    }

    /// The book id of the currently-open reader, if any.
    var activeBookID: UUID? { readerBookID }

    /// Fallback of last resort: a staged open whose deferred push lost every
    /// re-arm signal (all known signal paths are now awaited — this guards the
    /// unknown ones). Trigger: a book is staged (`readerBookID` set) but
    /// nothing was ever pushed, no retry is armed, and the driver is fully
    /// idle — a state no live open can occupy. Clearing it lets the current
    /// tap open normally instead of being ignored forever. Delete once device
    /// logs confirm the log line below never fires.
    private func resetStrandedStagedOpenIfNeeded() {
        guard readerBookID != nil,
              !isReaderPresented,
              presentedReaderController == nil,
              pendingPushRetryTask == nil,
              !isProgrammaticPopPending,
              !transitionDriver.isTransitionActive
        else { return }

        AppLogger.info("⟐ coordinator reset stranded staged open bookID=\(String(describing: readerBookID))")
        readerBookID = nil
        source = nil
        pendingDestinationFactory = nil
        pendingDestinationViewController = nil
        pendingOpenCompletion = nil
        pendingCloseAfterPush = false
    }

    /// Whether a fresh shelf tap should be ignored because a reader is already
    /// staged or on screen. Call this instead of reading `isReaderPresented`
    /// directly from the shelf: it first self-heals a stranded state (a reader
    /// controller removed by an external agent, e.g. SwiftUI reconciling its
    /// `NavigationStack`, or a staged open whose deferred push never fired),
    /// so a genuinely idle shelf can never get permanently stuck ignoring
    /// every tap.
    func shouldIgnoreOpenRequest() -> Bool {
        reconcileIfReaderDetached()
        resetStrandedStagedOpenIfNeeded()
        return isReaderPresented || readerBookID != nil
    }
}

// MARK: - Environment bridge
//
// Optional coordinator injected by migrated entry points (currently the
// bookshelf push). A reader without one is either presented modally (in-app
// browser, now-playing hub, Open In) or pushed onto a book detail's own SwiftUI
// stack (`readerUsesParentNavigationStack`), so a missing coordinator does not
// mean modal; both close through their presentation binding. Keeping this
// optional means the same `BookReaderView` works for both push and modal paths
// without branching on presentation style.

private struct ReaderNavigatorKey: EnvironmentKey {
    static let defaultValue: ReaderNavigationCoordinator? = nil
}

extension EnvironmentValues {
    var readerNavigator: ReaderNavigationCoordinator? {
        get { self[ReaderNavigatorKey.self] }
        set { self[ReaderNavigatorKey.self] = newValue }
    }
}
