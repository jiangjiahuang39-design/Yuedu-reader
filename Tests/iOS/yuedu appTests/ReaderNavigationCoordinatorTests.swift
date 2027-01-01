import Testing
import Foundation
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
