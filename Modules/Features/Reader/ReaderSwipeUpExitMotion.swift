import UIKit

/// Pure math for the paged reader's swipe-up-to-exit gesture: a bright
/// circular arrow badge with a progress ring and a caption below it appears
/// in the upper reading area while the finger travels up; releasing past the
/// commit point closes the reader. Scroll mode never installs this gesture.
/// Stateless like `ReaderCoverPageMotion` so the thresholds are unit-testable.
enum ReaderSwipeUpExitMotion {
    /// Upward finger travel (pt) that maps to 100% progress.
    static let fullProgressTranslation: CGFloat = 180
    /// Progress at or above which releasing the finger exits the reader.
    static let commitProgress: CGFloat = 0.55
    /// Upward fling velocity (pt/s, negative = up) that commits before the
    /// distance threshold is reached.
    static let commitVelocityY: CGFloat = -1100
    /// A fling still needs this much progress so a stray flick can't exit.
    static let flingMinimumProgress: CGFloat = 0.18

    // Legacy chip metrics kept for compatibility with motion math tests.
    static let chipDiameter: CGFloat = 54
    static let chipIconPointSize: CGFloat = 22
    static let chipRise: CGFloat = 96
    static let chipRestBottomInset: CGFloat = 48
    static let minChipScale: CGFloat = 0.35

    // Upper-area arrow badge + caption metrics.
    static let badgeDiameter: CGFloat = 46
    static let badgeIconPointSize: CGFloat = 18
    static let badgeRingLineWidth: CGFloat = 2
    static let badgeCaptionSpacing: CGFloat = 8
    static let badgeTopOffset: CGFloat = 76
    static let badgeRise: CGFloat = 18
    static let badgeBackgroundAlpha: CGFloat = 0.90
    static let badgeBrightenFactor: CGFloat = 0.18
    static let minPillScale: CGFloat = 0.84

    // Legacy alias kept for compatibility.
    static let pillHeight: CGFloat = 40
    static let pillTopInset: CGFloat = 16
    static let pillEntryOffsetY: CGFloat = -12

    /// Extra scale "pop" once the gesture passes the commit point.
    static let armedScaleBoost: CGFloat = 1.08
    static let armedSpringDuration: TimeInterval = 0.32
    static let armedSpringDamping: CGFloat = 0.68
    static let cancelSettleDuration: TimeInterval = 0.25
    static let commitFadeDuration: TimeInterval = 0.14

    /// The pan may only begin on a clearly upward drag, so horizontal
    /// page-turn pans and downward drags keep their normal behavior.
    static func shouldBegin(velocity: CGPoint) -> Bool {
        velocity.y < 0 && abs(velocity.y) > abs(velocity.x) * 1.4
    }

    static func progress(forTranslationY translationY: CGFloat) -> CGFloat {
        guard translationY < 0 else { return 0 }
        return min(-translationY / fullProgressTranslation, 1)
    }

    static func ringProgress(forProgress progress: CGFloat) -> CGFloat {
        min(max(progress, 0) / commitProgress, 1)
    }

    static func chipScale(forProgress progress: CGFloat) -> CGFloat {
        minChipScale + (1 - minChipScale) * progress
    }

    static func pillScale(forProgress progress: CGFloat, armed: Bool) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        let entryProgress = min(clamped / 0.35, 1)
        let base = minPillScale + (1 - minPillScale) * entryProgress
        return armed ? base * armedScaleBoost : base
    }

    /// Fades in over the first 40% of the travel so the indicator never pops.
    static func chipAlpha(forProgress progress: CGFloat) -> CGFloat {
        min(max(progress, 0) * 2.5, 1)
    }

    static func chipCenterY(
        forProgress progress: CGFloat,
        viewHeight: CGFloat,
        bottomSafeInset: CGFloat
    ) -> CGFloat {
        viewHeight - bottomSafeInset - chipRestBottomInset - chipRise * progress
    }

    static func pillCenterY(
        topSafeInset: CGFloat,
        progress: CGFloat
    ) -> CGFloat {
        let clamped = min(max(progress, 0), 1)
        return topSafeInset + badgeTopOffset - badgeRise * clamped
    }

    static func shouldCommit(progress: CGFloat, velocityY: CGFloat) -> Bool {
        if progress >= commitProgress { return true }
        return velocityY <= commitVelocityY && progress >= flingMinimumProgress
    }

    static func hintKey(armed: Bool) -> String {
        armed ? "鬆手『退出閱讀』" : "上滑『退出閱讀』"
    }
}
