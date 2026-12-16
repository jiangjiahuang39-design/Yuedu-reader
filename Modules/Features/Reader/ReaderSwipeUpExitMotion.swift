import UIKit

/// Pure math for the paged reader's swipe-up-to-exit gesture: a flat, wide
/// rounded-rectangle container below the top bar holds a brightened circular
/// arrow badge with a progress ring and a caption. Releasing past the commit
/// point plays the completion animation and closes the reader.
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

    // Flat wide rounded-rectangle container + circular arrow badge metrics.
    static let pillHeight: CGFloat = 40
    static let pillCornerRadius: CGFloat = 13
    static let pillHorizontalPadding: CGFloat = 16
    static let badgeDiameter: CGFloat = 26
    static let badgeIconPointSize: CGFloat = 12
    static let badgeRingLineWidth: CGFloat = 1.75
    static let badgeCaptionSpacing: CGFloat = 10

    // Highest point sits at topSafeInset + 84 (top edge at topSafeInset + 64),
    // clearing the 52pt top reading bar.
    static let badgeTopOffset: CGFloat = 100
    static let badgeRise: CGFloat = 16
    static let pillTopInset: CGFloat = 16
    static let pillEntryOffsetY: CGFloat = -12

    static let pillBackgroundAlpha: CGFloat = 0.84
    static let badgeBackgroundAlpha: CGFloat = 0.95
    static let badgeBrightenFactor: CGFloat = 0.28
    static let minPillScale: CGFloat = 0.88

    /// Extra scale "pop" once the gesture passes the commit point.
    static let armedScaleBoost: CGFloat = 1.04
    static let armedSpringDuration: TimeInterval = 0.28
    static let armedSpringDamping: CGFloat = 0.72
    static let arrowRotationDuration: TimeInterval = 0.24
    static let cancelSettleDuration: TimeInterval = 0.24
    static let commitFadeDuration: TimeInterval = 0.24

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
