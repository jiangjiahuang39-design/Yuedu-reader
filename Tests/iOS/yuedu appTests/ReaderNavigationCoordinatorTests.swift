import Testing
import Foundation
import SwiftUI
import UIKit
@testable import yuedu_app

/// Covers the opening-transition gate that keeps non-first-page reader work
/// (neighbour pagination, cover decode) out of the card animation's render
/// pass. The gate's dangerous failure is parking a waiter that nothing will
/// ever release — that would stall an ordinary page turn forever, so both
/// tests here pin the "never latches closed" side of the contract.
///
/// The in-flight half (gate closed for the duration of a real push, waiters
/// released on commit) depends on UIKit transition timing and is verified on
/// device through the `⏱ reader.open.transition` and
/// `⏱ reader.open.deferredPreload` spans instead of a flaky unit test.
@MainActor
@Suite("ReaderNavigationCoordinator opening gate", .serialized)
struct ReaderNavigationOpeningGateTests {
    @Test("The default opening follows accessibility without a feature switch")
    func defaultOpeningPolicy() {
        let host = ReaderHostingController(content: AnyView(Color.red))
        #expect(host.hasDeferredReader == !UIAccessibility.isReduceMotionEnabled)
    }

    @Test("Only Reduce Motion mounts the reader immediately")
    func deferredReaderMount() {
        for deferred in [false, true] {
            let host = ReaderHostingController(content: AnyView(Color.red), reduceMotion: !deferred)
            #expect(host.navigationItem.hidesBackButton)
            #expect(host.hasDeferredReader == deferred)
            let originalView = host.view
            host.mountDeferredReader(trace: nil)
            #expect(!host.hasDeferredReader)
            #expect(host.navigationItem.hidesBackButton)
            host.mountDeferredReader(trace: nil)
            #expect(host.view === originalView)
        }
    }

    @Test("A shelf bar copy is consumed once and only for a cover-first push")
    func shelfBarLifetime() {
        let parent = UIView()
        let container = UIView(frame: CGRect(x: 0, y: 10, width: 390, height: 800))
        parent.addSubview(container)
        let frame = CGRect(x: 0, y: 47, width: 390, height: 44)
        for deferred in [false, true] {
            let host = ReaderHostingController(content: AnyView(Color.red), reduceMotion: !deferred)
            host.storeShelfBar(UIView(), frame: frame, in: parent)
            let copy = host.takeShelfBar(in: container)
            #expect((copy != nil) == deferred)
            if let copy {
                #expect(!copy.isUserInteractionEnabled)
                #expect(copy.accessibilityElementsHidden)
                #expect(copy.frame == frame.offsetBy(dx: 0, dy: -10))
            }
            #expect(host.takeShelfBar(in: container) == nil)
        }
    }

    @Test("Cover-first skips an early callback but does not wait again after a late one")
    func readerMountTiming() {
        var frames = ReaderNavigationCoordinator.OpeningFrames(last: 0)
        frames.firstCallback = 0.004
        #expect(!frames.permitsReaderMount(at: 0.007, started: 0, budget: 1.0 / 60))
        #expect(frames.permitsReaderMount(at: 0.010, started: 0, budget: 1.0 / 120))
        #expect(frames.permitsReaderMount(at: 0.026, started: 0, budget: 1.0 / 30))
        frames.firstCallback = 0.012
        #expect(!frames.permitsReaderMount(at: 0.012, started: 0, budget: 1.0 / 60))
        #expect(frames.permitsReaderMount(at: 0.029, started: 0, budget: 1.0 / 60))
        frames.firstCallback = 0.032
        #expect(frames.permitsReaderMount(at: 0.032, started: 0, budget: 1.0 / 60))
    }
    @Test("Detailed frame samples retain every over-budget interval in order")
    func detailedOpeningGaps() {
        var sample = ReaderNavigationCoordinator.OpeningFrames(last: 1)
        sample.recordGaps = true
        sample.sample(at: 1.04, budget: 0.016)
        sample.sample(at: 1.05, budget: 0.016)
        sample.sample(at: 1.10, budget: 0.016)
        #expect(sample.gaps.map { $0.start } == [1, 1.05])
        #expect(sample.gaps.count == sample.stalls)
        var summary = ReaderNavigationCoordinator.OpeningFrames(last: 1)
        summary.sample(at: 1.04, budget: 0.016)
        #expect(summary.stalls == 1)
        #expect(summary.gaps.isEmpty)
    }
    @Test("Only the last tap is released, once, after commit")
    func shelfReturnCommit() {
        var slot = ShelfReturnSlot()
        var opened = [Int]()
        slot.queue { opened.append(1) }
        slot.queue { opened.append(2) }
        slot.take()?()
        #expect(opened.isEmpty)
        slot.finish(completed: true)
        slot.take()?()
        slot.take()?()
        #expect(opened == [2])
    }

    @Test("Cancelled or invalidated returns cannot replay")
    func shelfReturnCancellation() {
        var slot = ShelfReturnSlot()
        var opened = false
        slot.queue { opened = true }
        slot.finish(completed: false)
        slot.finish(completed: true)
        slot.take()?()
        slot.queue { opened = true }
        slot.finish(completed: true)
        slot.discard("detach")
        slot.take()?()
        #expect(!opened)
    }


    @Test("Idle option sheets wait for accessory release and explicit requests bypass the wait")
    func optionSheetsDuringOpening() {
        #expect(!ReaderOpeningAccessories.mountPanels(deferred: true, requested: false))
        #expect(ReaderOpeningAccessories.mountPanels(deferred: true, requested: true))
        #expect(ReaderOpeningAccessories.mountPanels(deferred: false, requested: false))
        #expect(ReaderOpeningAccessories.mountPanels(deferred: false, requested: true))
    }

    @Test("Deadline sampling is trace-only, reads UIKit once and stops at completion")
    func openingDeadline() {
        var frames = ReaderNavigationCoordinator.OpeningFrames(last: 0)
        let duration = DSAnimation.readerBookOpeningDuration
        let firstLate = duration + 0.01
        var reads = 0
        func progress() -> CGFloat? { reads += 1; return 0.9 }
        frames.sampleDeadline(elapsed: firstLate, duration: duration, fraction: progress())
        frames.recordGaps = true
        frames.sampleDeadline(elapsed: duration - 0.01, duration: duration, fraction: progress())
        #expect(reads == 0)
        frames.sampleDeadline(elapsed: firstLate, duration: duration, fraction: progress())
        frames.sampleDeadline(elapsed: duration + 0.03, duration: duration, fraction: progress())
        frames.finish = duration + 0.04
        frames.sampleDeadline(elapsed: duration + 0.05, duration: duration, fraction: progress())
        #expect(reads == 1)
        #expect(frames.deadlineSample?.elapsed == firstLate)
        #expect(frames.deadlineSample?.fraction == 0.9)
        #expect(frames.callbacksPastDeadline == 2)
    }

    @Test("Only idle players wait for a pushed reader to settle")
    func openingAccessories() {
        typealias Policy = ReaderOpeningAccessories
        #expect(!Policy.deferMount(hasNavigator: false, released: false))
        #expect(Policy.deferMount(hasNavigator: true, released: false))
        #expect(!Policy.deferMount(hasNavigator: true, released: true))
        #expect(!Policy.mountPlayer(deferred: true, requested: false, source: .none))
        #expect(Policy.mountPlayer(deferred: true, requested: false, source: .tts))
        #expect(Policy.mountPlayer(deferred: true, requested: false, source: .audiobook))
        #expect(Policy.mountPlayer(deferred: true, requested: true, source: .none))
        #expect(Policy.mountPlayer(deferred: false, requested: false, source: .none))
    }

    @Test("A deferred drawer keeps the final pan position and drops cancelled input")
    func deferredDrawerInput() {
        var input = ReaderSideDrawerController.PendingInput(open: true)
        input.receive(.began)
        #expect(!input.open)
        input.receive(.changed(translationX: 15))
        input.receive(.changed(translationX: 70))
        #expect(input.translation == 70)
        input.receive(.ended(translationX: 90, velocityX: 210))
        #expect(input.translation == 90)
        if case .ended(_, let velocity)? = input.end {
            #expect(velocity == 210)
        } else {
            Issue.record("Missing terminal gesture")
        }
        input.receive(.began)
        input.receive(.cancelled)
        #expect(!input.dragging)
        #expect(input.translation == nil)
        #expect(input.end == nil)
    }
    @Test("Opening starts immediately and snapshots first-page readiness")
    func openingReadiness() {
        for ready in [false, true] {
            let coordinator = ReaderNavigationCoordinator()
            if ready { coordinator.signalReaderContentReady() }
            coordinator.startOpeningAnimation()
            defer { coordinator.finishOpeningAnimation() }
            #expect(coordinator.openingStartedWithoutContent == !ready)
            coordinator.signalReaderContentReady()
            coordinator.startOpeningAnimation()
            #expect(coordinator.openingStartedWithoutContent == !ready)
        }
    }

    @Test("Only animation gaps count and mount overlaps are a subset")
    func openingFrameWindows() {
        var frames = ReaderNavigationCoordinator.OpeningFrames(last: 10)
        frames.sample(at: 9, budget: 0.016)
        frames.sample(at: 10.016, budget: 0.016)
        frames.release = 10.020
        frames.positioned = 10.030
        frames.sample(at: 10.060, budget: 0.016)
        frames.sample(at: 10.100, budget: 0.016)
        frames.finish = 10.100
        frames.sample(at: 11, budget: 0.016)
        #expect(frames.stalls == 2)
        #expect(frames.mountStalls == 1)
        #expect(frames.worstAt == 10.016)
        #expect(abs(frames.lost - 0.052) < 0.000001)
    }

    @Test("an idle coordinator never parks a waiter")
    func idleGateReturnsImmediately() async {
        let coordinator = ReaderNavigationCoordinator()
        #expect(coordinator.isOpeningTransitionActive == false)
        // Reaching the next line at all is the assertion: a gate that parked
        // here would hang every page turn made on a settled reader.
        await coordinator.awaitOpeningTransitionEnd()
        #expect(coordinator.isOpeningTransitionActive == false)
    }

    @Test("an open that never starts a push leaves the gate open")
    func refusedOpenDoesNotCloseGate() async {
        // No navigation controller attached, so the push can never start. The
        // gate must not latch closed here: nothing would ever reopen it, and
        // every later deferred preload would park permanently.
        let coordinator = ReaderNavigationCoordinator()
        coordinator.open(
            bookID: UUID(),
            destination: { UIViewController() }
        )
        #expect(coordinator.isOpeningTransitionActive == false)
        await coordinator.awaitOpeningTransitionEnd()
    }
}
