import SwiftUI
import UIKit

enum ReaderQuickPageTurnOption: String, CaseIterable, Identifiable, Hashable {
    case slide
    case cover
    case curl
    case fastFade
    case scroll

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .slide: return "Slide"
        case .cover: return "覆蓋翻頁"
        case .curl: return "Curl"
        case .fastFade: return "Fast Fade"
        case .scroll: return "Scroll"
        }
    }

    var iconName: String {
        switch self {
        case .slide: return "arrow.left.square"
        case .cover: return "square.on.square"
        case .curl: return "doc"
        case .fastFade: return "bolt.square"
        case .scroll: return "doc.plaintext"
        }
    }
}

/// Which saved-background page the quick panel has pushed.
enum ReaderBackgroundEditorRoute: Hashable {
    case new
    case edit(UUID)

    var backgroundID: UUID? {
        if case .edit(let id) = self { return id }
        return nil
    }
}

private enum ReaderPanelTab: String, CaseIterable, Identifiable {
    case theme
    case text
    case paging

    var id: String { rawValue }

    var title: String {
        switch self {
        case .theme: return "主题"
        case .text: return "文字"
        case .paging: return "翻页"
        }
    }
}

private enum ReaderTypographyTab: String, CaseIterable, Identifiable {
    case body
    case headerFooter
    case chapterTitle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .body: return "正文"
        case .headerFooter: return "页眉页脚"
        case .chapterTitle: return "章节标题"
        }
    }
}

/// Warm frosted parchment palette shared by the top bar, bottom bar, floating
/// quick-mode tray, `主题` panel, and `排版` panel. Uses a fixed terracotta
/// orange accent instead of dynamic `Color.accentColor` (eliminating the
/// black-to-blue flash on first presentation).
struct ReaderPanelPalette {
    let isDark: Bool
    var tintBackground: UIColor? = nil

    private static func blended(_ base: UIColor, with tint: UIColor?, weight: CGFloat) -> UIColor {
        guard let tint else { return base }
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        guard base.getRed(&br, green: &bg, blue: &bb, alpha: &ba),
              tint.getRed(&tr, green: &tg, blue: &tb, alpha: &ta) else {
            return base
        }
        let w = max(0, min(1, weight))
        return UIColor(
            red: br * (1 - w) + tr * w,
            green: bg * (1 - w) + tg * w,
            blue: bb * (1 - w) + tb * w,
            alpha: 1
        )
    }

    var panelTint: Color {
        let base = isDark
            ? UIColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1)
            : UIColor(red: 0.96, green: 0.94, blue: 0.91, alpha: 1)
        return Color(uiColor: Self.blended(base, with: tintBackground, weight: 0.56)).opacity(0.86)
    }

    var barTint: Color {
        let base = isDark
            ? UIColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1)
            : UIColor(red: 0.96, green: 0.94, blue: 0.91, alpha: 1)
        return Color(uiColor: Self.blended(base, with: tintBackground, weight: 0.62))
            .opacity(isDark ? 0.84 : 0.85)
    }

    var panelBorder: Color {
        isDark
            ? Color.white.opacity(0.14)
            : Color.white.opacity(0.78)
    }

    var recessedWell: Color {
        isDark
            ? Color.white.opacity(0.08)
            : Color(red: 0.87, green: 0.83, blue: 0.77).opacity(0.42)
    }

    var trackUIColor: UIColor {
        isDark
            ? UIColor.white.withAlphaComponent(0.15)
            : UIColor(red: 0.83, green: 0.79, blue: 0.73, alpha: 0.72)
    }

    var controlFill: Color {
        let base = isDark
            ? UIColor(red: 0.24, green: 0.22, blue: 0.20, alpha: 1)
            : UIColor(red: 0.99, green: 0.97, blue: 0.94, alpha: 1)
        return Color(uiColor: Self.blended(base, with: tintBackground, weight: 0.40)).opacity(0.92)
    }

    var controlBorder: Color {
        isDark
            ? Color.white.opacity(0.12)
            : Color(red: 0.80, green: 0.75, blue: 0.68).opacity(0.55)
    }

    /// Soft terracotta orange accent.
    var accent: Color {
        isDark
            ? Color(red: 0.86, green: 0.57, blue: 0.39)
            : Color(red: 0.78, green: 0.48, blue: 0.29)
    }

    var accentUIColor: UIColor {
        isDark
            ? UIColor(red: 0.86, green: 0.57, blue: 0.39, alpha: 1)
            : UIColor(red: 0.78, green: 0.48, blue: 0.29, alpha: 1)
    }

    var accentSoftFill: Color {
        accent.opacity(isDark ? 0.22 : 0.14)
    }

    var textPrimary: Color {
        isDark
            ? Color(red: 0.93, green: 0.90, blue: 0.87)
            : Color(red: 0.19, green: 0.16, blue: 0.14)
    }

    var textSecondary: Color {
        isDark
            ? Color(red: 0.65, green: 0.61, blue: 0.56)
            : Color(red: 0.47, green: 0.43, blue: 0.39)
    }

    var divider: Color {
        isDark
            ? Color.white.opacity(0.12)
            : Color(red: 0.72, green: 0.67, blue: 0.60).opacity(0.36)
    }

    var shadow: Color {
        isDark
            ? Color.black.opacity(0.32)
            : Color(red: 0.26, green: 0.20, blue: 0.14).opacity(0.08)
    }

    @MainActor
    static func isDarkBackground(theme: ReaderTheme, settings: GlobalSettings) -> Bool {
        let resolution = settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: theme)
        if let custom = resolution.customBackground {
            return custom.isDark
        }
        return resolution.theme == .night
    }

    @MainActor
    static func make(theme: ReaderTheme, settings: GlobalSettings) -> ReaderPanelPalette {
        let resolution = settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: theme)
        let isDark = resolution.customBackground?.isDark ?? (resolution.theme == .night)
        let tint = resolution.customBackground.map { AppearanceThemePreset.hex($0.colorHex) }
            ?? resolution.theme.uiBackgroundColor
        return ReaderPanelPalette(isDark: isDark, tintBackground: tint)
    }
}

extension View {
    @ViewBuilder
    func panelAwareSectionSurface(embedsInPanel: Bool, fill: Color) -> some View {
        if embedsInPanel {
            self.listRowBackground(fill)
        } else {
            self.interfaceSectionSurface()
        }
    }
}

// MARK: - 主题面板 (主题 / 文字 / 翻页)

struct ReaderQuickThemePanelView: View {
    @Binding var fontSize: CGFloat
    @Binding var readerTheme: ReaderTheme
    let pageTurnOption: ReaderQuickPageTurnOption
    let isVerticalWritingMode: Bool
    let onSelectPageTurnOption: (ReaderQuickPageTurnOption) -> Void
    let onStartAutoRead: () -> Void
    let onCustomize: () -> Void
    var onOpenPaywall: ((PremiumFeature) -> Void)? = nil
    var allowsUserSelectedReaderFont = true
    var usesPublicationFontDefault = false

    @Bindable private var settings = GlobalSettings.shared
    @StateObject private var readerConfig = ReaderConfig.shared
    @ObservedObject private var subscriptionStore = SubscriptionStore.shared
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedTab: ReaderPanelTab = .theme
    @State private var backgroundEditor: ReaderBackgroundEditorRoute?
    @State private var isDraggingBrightness = false
    @State private var builtInOverrideVersion: Int = 0
    @Namespace private var tabNamespace

    /// Slimmer fixed height now that header title and morning auto-disable moved out.
    private static let fixedPanelDetentHeight: CGFloat = 382

    private var currentResolution: ReaderBackgroundResolution {
        settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: readerTheme)
    }

    private var palette: ReaderPanelPalette {
        ReaderPanelPalette.make(theme: readerTheme, settings: settings)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerArea
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 11) {
                        switch selectedTab {
                        case .theme:
                            themeTabContent
                        case .text:
                            textTabContent
                        case .paging:
                            pagingTabContent
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
                    .padding(.bottom, 22)
                    .animation(.easeOut(duration: 0.16), value: selectedTab)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: DSLayout.readableCompactWidth, alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(panelSurface(palette: palette))
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
            .toolbar(.hidden, for: .navigationBar)
            .tint(palette.accent)
            .navigationDestination(item: $backgroundEditor) { route in
                ReaderCustomBackgroundEditorView(
                    original: route.backgroundID.flatMap(settings.readerCustomBackground(id:)),
                    onSave: { saved in
                        if route == .new {
                            wear(saved)
                        }
                        backgroundEditor = nil
                    },
                    onDelete: { backgroundEditor = nil },
                    onRequestPaywall: { onOpenPaywall?($0) }
                )
            }
        }
        .presentationDetents(
            backgroundEditor == nil
                ? [.height(Self.fixedPanelDetentHeight)]
                : [.large]
        )
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
        .presentationBackground(.clear)
        .presentationBackgroundInteraction(.enabled)
    }

    // MARK: - Header & Segmented Tab Bar

    private var headerArea: some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(palette.textSecondary.opacity(0.38))
                .frame(width: 38, height: 4)
                .accessibilityHidden(true)

            segmentedTabBar
        }
    }

    private var segmentedTabBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(ReaderPanelTab.allCases.enumerated()), id: \.element.id) { index, tab in
                let isSelected = selectedTab == tab
                let tabShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                tabShape
                                    .fill(palette.controlFill)
                                    .overlay(
                                        tabShape.stroke(palette.accent.opacity(0.38), lineWidth: 0.8)
                                    )
                                    .shadow(color: palette.shadow, radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "readerThemeActiveTab", in: tabNamespace)
                            }
                        }
                        .contentShape(tabShape)
                }
                .buttonStyle(.plain)

                if index < ReaderPanelTab.allCases.count - 1 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 0.75, height: 13)
                        .opacity(isSelected || selectedTab == ReaderPanelTab.allCases[index + 1] ? 0 : 1)
                }
            }
        }
        .padding(3.5)
        .background(palette.recessedWell, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.controlBorder.opacity(0.6), lineWidth: 0.6)
        )
    }

    // MARK: - Tab 1: 主题

    private var themeTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            readingBackgroundSection
            fontSizeSection
            brightnessSection
        }
    }

    private var readingBackgroundSection: some View {
        let resolution = currentResolution
        return VStack(alignment: .leading, spacing: 7) {
            sectionTitle("阅读背景")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 11) {
                    ForEach(ReaderTheme.allCases, id: \.self) { background in
                        builtInThemeCard(background, resolution: resolution)
                    }
                    ForEach(ReaderCustomBackgroundLibrary.builtInPresets) { background in
                        presetBackgroundCard(background, resolution: resolution)
                    }
                    ForEach(settings.readerCustomBackgrounds) { background in
                        savedBackgroundCard(background, resolution: resolution)
                    }
                    addBackgroundCard
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 10)
            }
            .background(palette.recessedWell, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.controlBorder.opacity(0.5), lineWidth: 0.6)
            )
        }
    }

    private func builtInThemeCard(
        _ background: ReaderTheme,
        resolution: ReaderBackgroundResolution
    ) -> some View {
        let selected = !resolution.paintsWithAppearanceTheme
            && resolution.customBackground == nil
            && resolution.theme == background
        return Button {
            if settings.appearanceBindReaderTheme {
                let currentDark = settings.readerDarkMode
                let storage = ReaderBoundTheme.reading(background).storageValue
                if currentDark {
                    settings.appearanceBoundDarkReaderTheme = storage
                } else {
                    settings.appearanceBoundLightReaderTheme = storage
                }
            } else {
                if background != .night {
                    settings.readerCustomBackgroundID = nil
                }
            }
            AppearanceThemePreset.activeReaderTheme = nil
            withAnimation(.easeInOut(duration: 0.24)) {
                readerTheme = background
            }
        } label: {
            paperBackgroundCard(
                fill: background.previewBackgroundColor,
                image: nil,
                title: background.localizedTitle,
                lineColor: background.previewTextColor,
                selected: selected
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(background.localizedTitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func presetBackgroundCard(
        _ background: ReaderCustomBackground,
        resolution: ReaderBackgroundResolution
    ) -> some View {
        let selected = resolution.customBackground?.id == background.id
        return Button {
            wear(background)
        } label: {
            paperBackgroundCard(
                fill: Color(uiColor: AppearanceThemePreset.hex(background.colorHex)),
                image: nil,
                title: background.name,
                lineColor: Color(uiColor: AppearanceThemePreset.hex(background.resolvedTextColorHex)),
                selected: selected
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(background.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func savedBackgroundCard(
        _ background: ReaderCustomBackground,
        resolution: ReaderBackgroundResolution
    ) -> some View {
        let selected = resolution.customBackground?.id == background.id
        return Button {
            wear(background)
        } label: {
            paperBackgroundCard(
                fill: Color(uiColor: AppearanceThemePreset.hex(background.colorHex)),
                image: background.imageFileName.flatMap(ReaderCustomBackgroundStorageManager.shared.thumbnail(fileName:)),
                title: background.name,
                lineColor: Color(uiColor: AppearanceThemePreset.hex(background.resolvedTextColorHex)),
                selected: selected
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                backgroundEditor = .edit(background.id)
            } label: {
                Label(localized("編輯"), systemImage: "slider.horizontal.3")
            }
            Menu {
                Button(role: .destructive) {
                    settings.deleteReaderCustomBackground(id: background.id)
                } label: {
                    Label(String(format: localized("刪除「%@」"), background.name), systemImage: "trash")
                }
            } label: {
                Label(localized("刪除"), systemImage: "trash")
            }
        }
        .accessibilityLabel(background.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func paperBackgroundCard(
        fill: Color,
        image: UIImage?,
        title: String,
        lineColor: Color,
        selected: Bool
    ) -> some View {
        let cardWidth: CGFloat = 60
        let cardHeight: CGFloat = 76
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        return VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                shape.fill(fill)

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cardWidth, height: cardHeight)
                        .clipped()
                }

                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(lineColor.opacity(image == nil ? 0.28 : 0.45)).frame(width: 36, height: 3.2)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.22 : 0.38)).frame(width: 30, height: 3.2)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.18 : 0.32)).frame(width: 34, height: 3.2)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.14 : 0.26)).frame(width: 22, height: 3.2)
                }
                .padding(.leading, 10)
                .padding(.top, 17)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .background(Circle().fill(Color.white).padding(1))
                        .padding(5)
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipShape(shape)
            .overlay(
                shape.stroke(
                    selected ? palette.accent : palette.controlBorder.opacity(0.65),
                    lineWidth: selected ? 1.8 : 0.75
                )
            )
            .shadow(color: selected ? palette.accent.opacity(0.22) : palette.shadow, radius: selected ? 5 : 3, y: 1.5)

            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                .lineLimit(1)
                .frame(width: cardWidth)
        }
    }

    private var addBackgroundCard: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button {
            backgroundEditor = .new
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    shape.fill(palette.controlFill)
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(width: 60, height: 76)
                .overlay(
                    shape.strokeBorder(
                        palette.controlBorder,
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                )

                Text("自定义")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("自定義"))
    }

    private var fontSizeSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionTitle("字号")

            HStack(spacing: 0) {
                fontSizeButton(delta: -1, size: 15, isPrimary: false)

                Spacer(minLength: 8)

                Text("\(Int(fontSize))pt")
                    .font(.system(size: 16.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.textPrimary)

                Spacer(minLength: 8)

                fontSizeButton(delta: 1, size: 20, isPrimary: true)
            }
            .padding(4.5)
            .background(palette.recessedWell, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(palette.controlBorder.opacity(0.55), lineWidth: 0.6)
            )
            .accessibilityStepper(
                localized(ReadingSettingsScopeItem.fontSize.titleKey),
                valueText: "\(Int(fontSize))pt",
                onIncrement: { adjustFontSize(1) },
                onDecrement: { adjustFontSize(-1) }
            )
        }
    }

    private func fontSizeButton(delta: CGFloat, size: CGFloat, isPrimary: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            adjustFontSize(delta)
        } label: {
            Text("A")
                .font(.system(size: size, weight: isPrimary ? .semibold : .regular, design: .serif))
                .foregroundStyle(isPrimary ? palette.accent : palette.textPrimary)
                .frame(width: 82, height: 35)
                .background(palette.controlFill, in: shape)
                .overlay(
                    shape.stroke(palette.controlBorder.opacity(0.45), lineWidth: 0.6)
                )
                .shadow(color: palette.shadow, radius: 3, y: 1)
                .contentShape(shape)
        }
        .buttonStyle(PanelPressScaleStyle())
        .buttonRepeatBehavior(.enabled)
    }

    private var brightnessSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionTitle("亮度")
                Spacer()
                if isDraggingBrightness {
                    Text("\(Int((settings.readerBrightness * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(palette.accentSoftFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                Button {
                    settings.followSystemBrightness.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: settings.followSystemBrightness ? "sun.max.fill" : "sun.max")
                            .font(.system(size: 10.5))
                        Text("自动")
                            .font(.system(size: 11.5, weight: settings.followSystemBrightness ? .semibold : .regular))
                    }
                    .foregroundStyle(settings.followSystemBrightness ? palette.accent : palette.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        settings.followSystemBrightness ? palette.accentSoftFill : palette.controlFill,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            settings.followSystemBrightness ? palette.accent.opacity(0.55) : palette.controlBorder.opacity(0.5),
                            lineWidth: 0.8
                        )
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Image(systemName: "sun.min")
                    .font(.system(size: 14.5))
                    .foregroundStyle(palette.textSecondary)

                WarmUISlider(
                    value: Binding(
                        get: { settings.readerBrightness },
                        set: { value in
                            settings.followSystemBrightness = false
                            settings.readerBrightness = value
                        }
                    ),
                    range: 0.05...1.0,
                    activeColor: palette.accentUIColor,
                    trackColor: palette.trackUIColor,
                    onEditingChanged: { editing in
                        withAnimation(.easeOut(duration: 0.14)) {
                            isDraggingBrightness = editing
                        }
                    }
                )
                .frame(height: 28)

                Image(systemName: "sun.max")
                    .font(.system(size: 17.5))
                    .foregroundStyle(palette.textPrimary)
            }
            .padding(.horizontal, 2)
        }
    }

    // MARK: - Tab 2: 文字

    private var textTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("阅读样式")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        styleChip(
                            title: localized("ReadingStyle.None"),
                            selected: settings.readerReadingStyleID == nil,
                            locked: false
                        ) {
                            ReadingStyleActions.remove()
                        }

                        ForEach(ReadingStyleActions.mine) { style in
                            styleChip(
                                title: style.name,
                                selected: settings.readerReadingStyleID == style.id,
                                locked: !subscriptionStore.hasAccess(.readingStyles)
                            ) {
                                ReadingStyleActions.apply(
                                    styleID: style.id,
                                    isProActive: subscriptionStore.hasAccess(.readingStyles),
                                    onOpenPaywall: { onOpenPaywall?($0) }
                                )
                            }
                        }

                        ForEach(ReadingStyleActions.builtInGroups, id: \.language) { group in
                            ForEach(group.styles) { style in
                                let _ = builtInOverrideVersion
                                let isOverridden = settings.hasBuiltInReadingStyleOverride(id: style.id)
                                styleChip(
                                    title: style.name,
                                    selected: settings.readerReadingStyleID == style.id,
                                    locked: !subscriptionStore.hasAccess(.readingStyles),
                                    isOverridden: isOverridden
                                ) {
                                    ReadingStyleActions.apply(
                                        styleID: style.id,
                                        isProActive: subscriptionStore.hasAccess(.readingStyles),
                                        onOpenPaywall: { onOpenPaywall?($0) }
                                    )
                                }
                                .contextMenu {
                                    Button {
                                        settings.saveCurrentReadingSetupAsBuiltInOverride(id: style.id)
                                    } label: {
                                        Label("用当前设置覆盖「\(style.name)」", systemImage: "square.and.arrow.down")
                                    }
                                    if isOverridden {
                                        Button(role: .destructive) {
                                            settings.resetBuiltInReadingStyleOverride(id: style.id)
                                        } label: {
                                            Label("恢复默认设置", systemImage: "arrow.counterclockwise")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onReceive(NotificationCenter.default.publisher(for: .builtInReadingStyleOverridesDidChange)) { _ in
                    builtInOverrideVersion += 1
                }
            }

            if allowsUserSelectedReaderFont {
                VStack(alignment: .leading, spacing: 6) {
                    sectionTitle("字体")
                    Menu {
                        fontMenuItem(
                            localized(usesPublicationFontDefault ? "書籍預設字體" : "系統字體"),
                            postScriptName: nil
                        )
                        if let selected = settings.selectedReaderFontPostScript,
                           !settings.userFonts.contains(where: { $0.postScriptName == selected }) {
                            fontMenuItem(currentFontName, postScriptName: selected)
                        }
                        if !settings.userFonts.isEmpty {
                            Section(localized("已匯入字體")) {
                                ForEach(settings.userFonts, id: \.id) { font in
                                    fontMenuItem(font.displayName, postScriptName: font.postScriptName)
                                }
                            }
                        }
                    } label: {
                        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                        HStack {
                            Text(currentFontName)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(palette.controlFill, in: shape)
                        .overlay(shape.stroke(palette.controlBorder, lineWidth: 0.7))
                    }
                }
            }

            panelCard(palette: palette, verticalPadding: 9) {
                // Keep the card's total height unchanged: the smaller inter-row spacing
                // compensates for the title's 3pt downward optical adjustment.
                VStack(alignment: .leading, spacing: 7.5) {
                    HStack {
                        Text("字体粗细")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 3)
                    HStack(spacing: 10) {
                        Text("细").font(.caption).foregroundStyle(palette.textSecondary)
                        WarmUISlider(
                            value: bodyWeightLevel,
                            range: 0...25,
                            activeColor: palette.accentUIColor,
                            trackColor: palette.trackUIColor,
                            step: 1
                        )
                        Text("粗").font(.caption).foregroundStyle(palette.textSecondary)
                        Button {
                            readerConfig.readerBodyFontStrokeWidth = 0
                        } label: {
                            Text(readerConfig.readerBodyFontStrokeWidth == 0
                                 ? "默认"
                                 : String(format: "%+.1f", readerConfig.readerBodyFontStrokeWidth))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(palette.textSecondary)
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("恢复默认字体粗细")
                    }

                    rowDivider

                    HStack {
                        Text("文字颜色")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        if hasReaderTextColorOverride {
                            Button("恢复默认") {
                                setReaderTextColor(nil)
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(palette.accent)
                            .padding(.trailing, 4)
                        }
                        ColorPicker("", selection: readerTextColorBinding, supportsOpacity: false)
                            .labelsHidden()
                            .scaleEffect(0.92)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("繁简转换")
                HStack(spacing: 6) {
                    ForEach(TextConversion.allCases, id: \.self) { mode in
                        let selected = settings.textConversion == mode
                        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                        Button {
                            settings.textConversion = mode
                        } label: {
                            Text(mode.localizedTitle)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 32)
                                .background(selected ? palette.accentSoftFill : palette.controlFill, in: shape)
                                .overlay(
                                    shape.stroke(selected ? palette.accent.opacity(0.6) : palette.controlBorder.opacity(0.5), lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func styleChip(
        title: String,
        selected: Bool,
        locked: Bool,
        isOverridden: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                if isOverridden {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 4, height: 4)
                }
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(selected ? palette.accent : palette.textPrimary)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(selected ? palette.accentSoftFill : palette.controlFill, in: shape)
            .overlay(
                shape.stroke(selected ? palette.accent.opacity(0.75) : palette.controlBorder.opacity(0.6), lineWidth: selected ? 1.2 : 0.7)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private var currentFontName: String {
        ReaderFontDisplayName.name(
            for: settings.selectedReaderFontPostScript,
            defaultName: localized(usesPublicationFontDefault ? "書籍預設字體" : "系統字體")
        )
    }

    private var wornSavedBackground: ReaderCustomBackground? {
        readerTheme.activeReaderBackgroundID.flatMap(settings.readerCustomBackground(id:))
    }

    private var hasReaderTextColorOverride: Bool {
        if let background = wornSavedBackground { return background.textColorHex != nil }
        return settings.readerTextColorOverride(for: readerTheme) != nil
    }

    private func setReaderTextColor(_ rgbHex: UInt32?) {
        if let background = wornSavedBackground {
            settings.setReaderCustomBackgroundTextColor(rgbHex, id: background.id)
        } else {
            settings.setReaderTextColorOverride(rgbHex, for: readerTheme)
        }
    }

    private var bodyWeightLevel: Binding<Double> {
        Binding(
            get: { Double(UserReaderFontResolver.bodyWeightLevel(readerConfig.readerBodyFontStrokeWidth)) },
            set: { readerConfig.readerBodyFontStrokeWidth = UserReaderFontResolver.bodyWeightAdjustment(level: Float($0)) }
        )
    }

    private var readerTextColorBinding: Binding<Color> {
        Binding(
            get: { Color(uiColor: readerTheme.uiTextColor) },
            set: { newColor in
                let uiColor = UIColor(newColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
                    let hex = (UInt32((r * 255).rounded()) << 16)
                        | (UInt32((g * 255).rounded()) << 8)
                        | UInt32((b * 255).rounded())
                    setReaderTextColor(hex)
                }
            }
        )
    }

    private func fontMenuItem(_ name: String, postScriptName: String?) -> some View {
        Button {
            settings.selectedReaderFontPostScript = postScriptName
        } label: {
            if settings.selectedReaderFontPostScript == postScriptName {
                Label(name, systemImage: "checkmark")
            } else {
                Text(name)
            }
        }
    }

    // MARK: - Tab 3: 翻页

    private var pagingTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("翻页方式")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ReaderQuickPageTurnOption.allCases) { option in
                            let selected = pageTurnOption == option
                            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                            Button {
                                onSelectPageTurnOption(option)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: option.iconName)
                                        .font(.system(size: 12))
                                    Text(localized(pageTurnTitleKey(for: option)))
                                        .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                                .padding(.horizontal, 13)
                                .frame(height: 36)
                                .background(selected ? palette.accentSoftFill : palette.controlFill, in: shape)
                                .overlay(
                                    shape.stroke(selected ? palette.accent.opacity(0.75) : palette.controlBorder.opacity(0.55), lineWidth: selected ? 1.2 : 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            panelCard(palette: palette, verticalPadding: 8) {
                VStack(spacing: 7) {
                    compactToggle("上滑退出阅读", isOn: $settings.readerSwipeUpToExit)
                    rowDivider
                    compactToggle("下拉加入书签", isOn: $settings.readerPullDownToBookmark)
                    rowDivider
                    compactToggle("保持屏幕常亮", isOn: $settings.readerKeepsScreenAwake)
                    rowDivider
                    compactToggle("自动接续阅读", isOn: $settings.readerAutoResume)
                }
            }
        }
    }

    private func compactToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.textPrimary)
        }
        .tint(palette.accent)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(palette.textSecondary)
            .padding(.leading, 2)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(height: 0.6)
    }

    // MARK: - Actions

    private func adjustFontSize(_ delta: CGFloat) {
        fontSize = GlobalSettings.clampedReaderFontSize((fontSize + delta).rounded())
    }

    private func applyFollowSystemAppearance(_ isOn: Bool) {
        settings.setReaderFollowsDevice(isOn, deviceIsDark: colorScheme == .dark)
    }

    private func wear(_ background: ReaderCustomBackground) {
        // Apply the preset BEFORE updating readerTheme so .white -> .night never
        // renders one intermediate frame of pure black (#000000).
        AppearanceThemePreset.activeReaderTheme = settings.readerBackgroundPreset(for: background)
        withAnimation(.easeInOut(duration: 0.24)) {
            readerTheme = settings.wearReaderCustomBackground(
                background,
                over: readerTheme,
                deviceIsDark: colorScheme == .dark
            )
        }
    }

    private func pageTurnTitleKey(for option: ReaderQuickPageTurnOption) -> String {
        option == .scroll && isVerticalWritingMode ? "右往左" : option.titleKey
    }
}

// MARK: - 排版面板 (正文 / 页眉页脚 / 章节标题)

struct ReaderTypographyPanelView: View {
    let readerTheme: ReaderTheme
    var readerSafeTop: CGFloat = 0
    var readerSafeBottom: CGFloat = 0
    var usesPublicationFontDefault: Bool = false

    @Bindable private var settings = GlobalSettings.shared
    @StateObject private var readerConfig = ReaderConfig.shared
    @State private var selectedTab: ReaderTypographyTab = .body
    @State private var showingLayoutResetConfirmation = false
    @Namespace private var tabNamespace

    private static let fixedPanelDetentHeight: CGFloat = 406

    private var palette: ReaderPanelPalette {
        ReaderPanelPalette.make(theme: readerTheme, settings: settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Capsule()
                    .fill(palette.textSecondary.opacity(0.38))
                    .frame(width: 38, height: 4)
                    .accessibilityHidden(true)

                typographyTabBar
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 10)

            switch selectedTab {
            case .body:
                ScrollView(.vertical, showsIndicators: false) {
                    bodyLayoutTab
                        .padding(.horizontal, 18)
                        .padding(.top, 2)
                        .padding(.bottom, 28)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: .infinity, alignment: .top)

            case .headerFooter:
                ReaderBarLayoutEditorView(
                    theme: readerTheme,
                    readerSafeTop: readerSafeTop,
                    readerSafeBottom: readerSafeBottom,
                    embedsInPanel: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .chapterTitle:
                ChapterTitleStyleSettingsView(embedsInPanel: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: DSLayout.readableCompactWidth, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(panelSurface(palette: palette))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        .tint(palette.accent)
        .presentationDetents([.height(Self.fixedPanelDetentHeight)])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
        .presentationBackground(.clear)
        .presentationBackgroundInteraction(.enabled)
        .alert(localized("重設排版？"), isPresented: $showingLayoutResetConfirmation) {
            Button(localized("重設"), role: .destructive) {
                readerConfig.lineHeightMultiple = 1.65
                readerConfig.letterSpacing = 0
                readerConfig.paragraphSpacingMultiplier = 0.8
                settings.readerFirstLineIndent = ReaderFirstLineIndent.default
                settings.readerTextAlignment = .justified
                settings.readerBottomJustify = true
                readerConfig.pageMarginH = ReaderSettingsView.defaultPageMarginH
                readerConfig.pageMarginV = 16
                readerConfig.pageMarginTop = 16
                readerConfig.pageMarginBottom = 16
            }
            Button(localized("取消"), role: .cancel) {}
        } message: {
            Text(localized("行距、字距、段距與頁面邊距會回到預設值。"))
        }
    }

    private var typographyTabBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(ReaderTypographyTab.allCases.enumerated()), id: \.element.id) { index, tab in
                let isSelected = selectedTab == tab
                let tabShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                tabShape
                                    .fill(palette.controlFill)
                                    .overlay(
                                        tabShape.stroke(palette.accent.opacity(0.38), lineWidth: 0.8)
                                    )
                                    .shadow(color: palette.shadow, radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "readerTypographyActiveTab", in: tabNamespace)
                            }
                        }
                        .contentShape(tabShape)
                }
                .buttonStyle(.plain)

                if index < ReaderTypographyTab.allCases.count - 1 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 0.75, height: 13)
                        .opacity(isSelected || selectedTab == ReaderTypographyTab.allCases[index + 1] ? 0 : 1)
                }
            }
        }
        .padding(3.5)
        .background(palette.recessedWell, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(palette.controlBorder.opacity(0.6), lineWidth: 0.6)
        )
    }

    private var bodyLayoutTab: some View {
        VStack(alignment: .leading, spacing: 9) {
            if usesPublicationFontDefault {
                panelCard(palette: palette, verticalPadding: 8) {
                    Toggle(isOn: $settings.readerUsesBookSpacing) {
                        Text("套用书本间距")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .tint(palette.accent)
                }
            }

            panelCard(palette: palette, verticalPadding: 8) {
                VStack(spacing: 8) {
                    inlineSliderRow(
                        title: "行间距",
                        valueText: String(format: "%.2f", readerConfig.lineHeightMultiple),
                        value: Binding(
                            get: { Double(readerConfig.lineHeightMultiple) },
                            set: { readerConfig.lineHeightMultiple = CGFloat($0) }
                        ),
                        range: 1.0...2.4,
                        step: 0.05
                    )
                    rowDivider
                    inlineSliderRow(
                        title: "字间距",
                        valueText: String(format: "%.1f", readerConfig.letterSpacing),
                        value: Binding(
                            get: { Double(readerConfig.letterSpacing) },
                            set: { readerConfig.letterSpacing = CGFloat($0) }
                        ),
                        range: 0...12,
                        step: 0.5
                    )
                    rowDivider
                    inlineSliderRow(
                        title: "段间距",
                        valueText: String(format: "%.2f", readerConfig.paragraphSpacingMultiplier),
                        value: Binding(
                            get: { Double(readerConfig.paragraphSpacingMultiplier) },
                            set: { readerConfig.paragraphSpacingMultiplier = CGFloat($0) }
                        ),
                        range: 0.0...1.2,
                        step: 0.05
                    )
                    rowDivider
                    inlineSliderRow(
                        title: "首行缩进",
                        valueText: String(format: "%.1f字", settings.readerFirstLineIndent),
                        value: Binding(
                            get: { Double(settings.readerFirstLineIndent) },
                            set: { settings.readerFirstLineIndent = CGFloat($0) }
                        ),
                        range: Double(ReaderFirstLineIndent.range.lowerBound)...Double(ReaderFirstLineIndent.range.upperBound),
                        step: Double(ReaderFirstLineIndent.step)
                    )
                }
            }

            panelCard(palette: palette, verticalPadding: 8) {
                VStack(spacing: 8) {
                    inlineSliderRow(
                        title: "左右边距",
                        valueText: "\(Int(readerConfig.pageMarginH))pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginH) },
                            set: { readerConfig.pageMarginH = CGFloat($0) }
                        ),
                        range: 0...60,
                        step: 1
                    )
                    rowDivider
                    inlineSliderRow(
                        title: "上边距",
                        valueText: "\(Int(readerConfig.pageMarginTop))pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginTop) },
                            set: { readerConfig.pageMarginTop = CGFloat($0) }
                        ),
                        range: Double(ReaderVerticalMargin.range.lowerBound)...Double(ReaderVerticalMargin.range.upperBound),
                        step: 1
                    )
                    rowDivider
                    inlineSliderRow(
                        title: "下边距",
                        valueText: "\(Int(readerConfig.pageMarginBottom))pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginBottom) },
                            set: { readerConfig.pageMarginBottom = CGFloat($0) }
                        ),
                        range: Double(ReaderVerticalMargin.range.lowerBound)...Double(ReaderVerticalMargin.range.upperBound),
                        step: 1
                    )
                }
            }

            HStack(spacing: 8) {
                ForEach(ReaderBodyTextAlignment.allCases, id: \.self) { alignment in
                    let selected = settings.readerTextAlignment == alignment
                    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                    Button {
                        settings.readerTextAlignment = alignment
                    } label: {
                        Text(localized(alignment.titleKey))
                            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(selected ? palette.accentSoftFill : palette.controlFill, in: shape)
                            .overlay(
                                shape.stroke(selected ? palette.accent.opacity(0.6) : palette.controlBorder.opacity(0.5), lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            panelCard(palette: palette, verticalPadding: 8) {
                Toggle(isOn: $settings.readerBottomJustify) {
                    Text("底部齐平")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                }
                .tint(palette.accent)
            }

            Button {
                showingLayoutResetConfirmation = true
            } label: {
                Text("恢复默认")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
    }

    private func inlineSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 56, alignment: .leading)

            WarmUISlider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { newValue in
                        let stepped = (newValue / step).rounded() * step
                        value.wrappedValue = min(max(stepped, range.lowerBound), range.upperBound)
                    }
                ),
                range: range,
                activeColor: palette.accentUIColor,
                trackColor: palette.trackUIColor
            )
            .frame(height: 28)

            Text(valueText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.accent)
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(palette.divider)
            .frame(height: 0.6)
    }
}

// MARK: - Shared Surface & Controls

private func panelSurface(palette: ReaderPanelPalette) -> some View {
    let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
    return ZStack {
        shape.fill(.ultraThinMaterial)
        shape.fill(palette.panelTint)
    }
    .overlay(
        shape.stroke(palette.panelBorder, lineWidth: 1)
    )
    .shadow(color: palette.shadow, radius: 18, y: -4)
}

private func panelCard<Content: View>(
    palette: ReaderPanelPalette,
    verticalPadding: CGFloat = 10,
    @ViewBuilder content: () -> Content
) -> some View {
    let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
    return content()
        .padding(.horizontal, 13)
        .padding(.vertical, verticalPadding)
        .background(palette.controlFill.opacity(0.78), in: shape)
        .overlay(
            shape.stroke(palette.controlBorder.opacity(0.55), lineWidth: 0.65)
        )
}

struct WarmUISlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let activeColor: UIColor
    let trackColor: UIColor
    var step: Float? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(value)
        slider.minimumTrackTintColor = activeColor
        slider.maximumTrackTintColor = trackColor
        slider.setThumbImage(Self.makeThumbImage(diameter: 20), for: .normal)
        slider.setThumbImage(Self.makeThumbImage(diameter: 22), for: .highlighted)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.touchDown), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.touchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.minimumTrackTintColor = activeColor
        slider.maximumTrackTintColor = trackColor
        if !slider.isTracking && abs(Double(slider.value) - value) > 0.0005 {
            slider.value = Float(value)
        }
    }

    private static func makeThumbImage(diameter: CGFloat) -> UIImage {
        let shadowPadding: CGFloat = 5
        let size = CGSize(width: diameter + shadowPadding * 2, height: diameter + shadowPadding * 2)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(
                offset: CGSize(width: 0, height: 1.5),
                blur: 3.5,
                color: UIColor.black.withAlphaComponent(0.18).cgColor
            )
            cg.setFillColor(UIColor.white.cgColor)
            let rect = CGRect(x: shadowPadding, y: shadowPadding, width: diameter, height: diameter)
            cg.fillEllipse(in: rect)
        }
    }

    final class Coordinator: NSObject {
        var parent: WarmUISlider
        init(_ parent: WarmUISlider) { self.parent = parent }

        @objc func valueChanged(_ sender: UISlider) {
            if let step = parent.step, step > 0 {
                let ticks = ((sender.value - sender.minimumValue) / step).rounded()
                sender.value = sender.minimumValue + ticks * step
                guard Double(sender.value) != parent.value else { return }
            }
            parent.value = Double(sender.value)
        }

        @objc func touchDown() {
            parent.onEditingChanged(true)
        }

        @objc func touchUp() {
            parent.onEditingChanged(false)
        }
    }
}

private struct PanelPressScaleStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Kept internal so existing unit tests or previews referencing `ReaderQuickPanelBackgroundTile` continue to compile.
struct ReaderQuickPanelBackgroundTile: View {
    let fill: Color
    let image: UIImage?
    let title: String
    let titleColor: Color
    let selected: Bool

    private static let width = DSLayout.readerQuickPanelBackgroundTileWidth
    private static let height = DSLayout.readerQuickPanelReadingBackgroundTileHeight

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(fill)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.width, height: Self.height)
                    .clipped()
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }

            Text(title)
                .font(DSFont.caption)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .foregroundStyle(titleColor)
                .padding(.horizontal, DSSpacing.sm)
                .padding(.bottom, DSSpacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .accessibilityHidden(true)

            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.78, green: 0.48, blue: 0.29))
                    .padding(6)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    selected ? Color(red: 0.78, green: 0.48, blue: 0.29) : DSColor.separator,
                    lineWidth: selected ? 2 : 1
                )
        )
        .shadow(color: DSColor.shadow, radius: 6, y: 1)
    }
}

#Preview("主题面板") {
    ReaderQuickThemePanelView(
        fontSize: .constant(19),
        readerTheme: .constant(.sepia),
        pageTurnOption: .slide,
        isVerticalWritingMode: false,
        onSelectPageTurnOption: { _ in },
        onStartAutoRead: {},
        onCustomize: {}
    )
}

#Preview("排版面板") {
    ReaderTypographyPanelView(readerTheme: .sepia)
}
