import YueduCoreText
import CoreText
import UIKit

enum UserReaderFontResolver {
    /// Reader policy applied before EPUB measurement, not an author CSS mutation.
    /// Nil/unavailable selections leave the publication resolver in control.
    static func epubOverride(postScriptName: String?, size: CGFloat, weight: Int, italic: Bool) -> UIFont? {
        guard let postScriptName, let base = UIFont(name: postScriptName, size: size) else { return nil }
        var font = weight >= 600 ? boldVersion(of: base, size: size) : base
        if italic && !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
            var traits = font.fontDescriptor.symbolicTraits
            traits.insert(.traitItalic)
            if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                font = preservingFamily(font, resolved: UIFont(descriptor: descriptor, size: size))
            }
            if !font.fontDescriptor.symbolicTraits.contains(.traitItalic) {
                font = HTMLAttributedStringBuilder.synthesizedObliqueFont(from: font)
            }
        }
        return font
    }

    /// A negative stroke width fills the glyph and expands its outline. CoreText
    /// interprets the value as a percentage of the point size, so this scales
    /// with the reader font without changing line metrics.
    private static let syntheticBoldStrokeWidth = -2.5 as NSNumber

    /// Read from `GlobalSettings.snapshot`, so chapter building can call it off main. A view
    /// that must redraw when the font changes reads `GlobalSettings.selectedReaderFontPostScript`
    /// through `postScriptName(_:)` instead.
    static var selectedPostScriptName: String? {
        postScriptName(GlobalSettings.snapshot.selectedReaderFontPostScript)
    }

    /// The stored selection as a font name: an empty one means the system font.
    static func postScriptName(_ selection: String?) -> String? {
        guard let selection, !selection.isEmpty else { return nil }
        return selection
    }

    static func bodyFont(size: CGFloat, isBold: Bool = false) -> UIFont {
        let baseFont = selectedFont(size: size) ?? UIFont.systemFont(ofSize: size)
        if bodyBoldRequested(isBold: isBold) {
            return boldVersion(of: baseFont, size: size)
        }
        return baseFont
    }

    // Preserve the stored sign convention. Only negative values reach Core Text as strokes.
    // Integer ticks avoid floating-point drift at the default: +1 → 0 → −4.
    static func bodyWeightLevel(_ width: Float) -> Float {
        guard width.isFinite else { return 5 }
        return 5 - (min(1, max(-4, width)) * 5).rounded()
    }

    static func bodyWeightAdjustment(level: Float) -> Float {
        guard level.isFinite else { return 0 }
        return (5 - min(25, max(0, level)).rounded()) / 5
    }

    static func bodyStrokeAttributes(strokeWidth: Float) -> [NSAttributedString.Key: Any] {
        guard strokeWidth.isFinite, strokeWidth < 0 else { return [:] }
        return [.strokeWidth: NSNumber(value: max(-4, strokeWidth))]
    }

    /// Thin filled glyphs, never outline-only strokes. Leave authored emphasis intact.
    static func lighterBodyFont(_ font: UIFont, adjustment: Float) -> UIFont {
        guard adjustment > 0, !font.fontDescriptor.symbolicTraits.contains(.traitBold) else { return font }
        let fraction = min(1, CGFloat(adjustment))
        let size = font.pointSize
        let traits = font.fontDescriptor.symbolicTraits
        if font.familyName == UIFont.systemFont(ofSize: size).familyName,
           font.fontName == UIFont.systemFont(ofSize: size).fontName {
            return UIFont.systemFont(ofSize: size, weight: .init(rawValue: UIFont.Weight.thin.rawValue * fraction))
        }
        let tag = NSNumber(value: 0x7767_6874) // OpenType wght
        if let axes = CTFontCopyVariationAxes(font as CTFont) as? [[CFString: Any]],
           let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber) == tag }),
           let low = axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber,
           let base = axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber {
            var values = CTFontCopyVariation(font as CTFont) as? [NSNumber: NSNumber] ?? [:]
            let current = (values[tag] ?? base).doubleValue
            values[tag] = NSNumber(value: current + (low.doubleValue - current) * Double(fraction))
            let key = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
            let descriptor = font.fontDescriptor.addingAttributes([key: values])
            return preservingFamily(font, resolved: UIFont(descriptor: descriptor, size: size))
        }
        func weight(_ face: UIFont) -> CGFloat {
            let info = face.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
            return CGFloat((info?[.weight] as? NSNumber)?.doubleValue ?? 0)
        }
        let original = weight(font)
        let lighter = UIFont.fontNames(forFamilyName: font.familyName).compactMap { name -> UIFont? in
            guard let face = UIFont(name: name, size: size),
                  face.fontDescriptor.symbolicTraits.contains(.traitItalic) == traits.contains(.traitItalic),
                  weight(face) < original else { return nil }
            return face
        }
        guard let minimum = lighter.map(weight).min() else { return font }
        let target = original + (minimum - original) * fraction
        return ([font] + lighter).min { abs(weight($0) - target) < abs(weight($1) - target) } ?? font
    }

    static func bodyBoldRequested(isBold: Bool) -> Bool {
        // The render snapshot is authoritative. ReaderConfig persists to global
        // settings later, so OR-ing that older value makes bold impossible to turn off.
        isBold
    }

    /// Returns the only extra attributed-string attributes required to render a
    /// requested bold face. The stroke is deliberately limited to fonts that
    /// have neither a native bold trait nor a variable-weight axis; regular-only
    /// custom fonts otherwise keep returning their unchanged Regular face from
    /// `UIFontDescriptor`, which is why the old "synthetic" bold was invisible.
    /// This compatibility path can be removed once CoreText exposes a real
    /// emboldening transform for static fonts.
    static func syntheticBoldAttributes(for font: UIFont, isBoldRequested: Bool) -> [NSAttributedString.Key: Any] { FontTraits.syntheticBoldAttributes(for: font, isBoldRequested: isBoldRequested) }

    /// Font for the in-content chapter title.
    /// - Parameters:
    ///   - weight: explicit title weight (no longer always bold).
    ///   - postScriptName: per-segment font override; `nil` follows the reader
    ///     font (or system font when none is selected).
    static func titleFont(size: CGFloat, weight: ChapterTitleWeight, postScriptName: String?) -> UIFont {
        namedFont(
            size: size,
            weight: weight.uiFontWeight,
            postScriptName: postScriptName ?? selectedPostScriptName
        )
    }

    /// `postScriptName` at `weight`, for text that picks its own face rather than
    /// inheriting the body's — chapter titles and the 頁眉／頁腳 (FB-126). A family with
    /// no face at that weight keeps the face it has (`weightedFont`). Nil, or a name no
    /// registered font answers to (an imported font deleted since, or a preset from a
    /// device that had it), is the system font.
    static func namedFont(size: CGFloat, weight: UIFont.Weight, postScriptName: String?) -> UIFont {
        let baseFont: UIFont
        if let postScriptName, let named = UIFont(name: postScriptName, size: size) {
            baseFont = named
        } else {
            baseFont = UIFont.systemFont(ofSize: size, weight: weight)
        }
        return weightedFont(baseFont, size: size, weight: weight)
    }

    private static func selectedFont(size: CGFloat) -> UIFont? {
        guard let postScriptName = selectedPostScriptName else { return nil }
        return UIFont(name: postScriptName, size: size)
    }

    /// Coerce `font` to `weight`. Uses the weight trait so system and most named
    /// fonts pick their matching face; for bold-ish weights also requests the
    /// bold symbolic trait so families that only expose bold via `traitBold`
    /// (not a weight axis) still resolve, and synthesises otherwise.
    private static func weightedFont(_ font: UIFont, size: CGFloat, weight: UIFont.Weight) -> UIFont {
        var descriptor = font.fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        if weight.rawValue >= UIFont.Weight.semibold.rawValue,
           let boldDescriptor = descriptor.withSymbolicTraits(.traitBold) {
            descriptor = boldDescriptor
        }
        return preservingFamily(font, resolved: UIFont(descriptor: descriptor, size: size))
    }

    static func boldVersion(of font: UIFont, size: CGFloat) -> UIFont { FontTraits.boldVersion(of: font, size: size) }

    /// Descriptor matching is allowed to leave the requested family: asking a
    /// Regular-only imported font for a Bold/weighted face returns a *system*
    /// face instead. That silently discarded the user's chosen font — the title
    /// simply kept looking like the system font no matter what was picked, since
    /// the chapter title's default weight is `.bold`. Keep the family the user
    /// selected; the missing weight is covered by `syntheticBoldAttributes`,
    /// which is exactly how the body text already handles Regular-only fonts.
    private static func preservingFamily(_ requested: UIFont, resolved: UIFont) -> UIFont {
        resolved.familyName == requested.familyName ? resolved : requested
    }

}
