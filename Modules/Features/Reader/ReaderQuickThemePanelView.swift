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
    case layout
    case paging

    var id: String { rawValue }

    var title: String {
        switch self {
        case .theme: return "主题"
        case .text: return "文字"
        case .layout: return "版式"
        case .paging: return "翻页"
        }
    }
}

/// Warm frosted parchment palette with a fixed terracotta orange accent (never
/// inherits dynamic `Color.accentColor`, eliminating the black-to-blue flash).
private struct ReaderPanelPalette {
    let isDark: Bool

    var panelTint: Color {
        isDark
            ? Color(red: 0.13, green: 0.12, blue: 0.11).opacity(0.84)
            : Color(red: 0.96, green: 0.94, blue: 0.91).opacity(0.84)
    }

    var panelBorder: Color {
        isDark
            ? Color.white.opacity(0.14)
            : Color.white.opacity(0.75)
    }

    var recessedWell: Color {
        isDark
            ? Color.white.opacity(0.08)
            : Color(red: 0.87, green: 0.83, blue: 0.77).opacity(0.42)
    }

    var controlFill: Color {
        isDark
            ? Color(red: 0.24, green: 0.22, blue: 0.20).opacity(0.92)
            : Color(red: 0.99, green: 0.97, blue: 0.94).opacity(0.92)
    }

    var actionFill: Color {
        isDark
            ? Color(red: 0.22, green: 0.20, blue: 0.18).opacity(0.88)
            : Color(red: 0.92, green: 0.89, blue: 0.84).opacity(0.82)
    }

    var actionPressedFill: Color {
        isDark
            ? Color(red: 0.29, green: 0.26, blue: 0.23).opacity(0.95)
            : Color(red: 0.87, green: 0.83, blue: 0.77).opacity(0.95)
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
            ? Color.white.opacity(0.10)
            : Color(red: 0.72, green: 0.67, blue: 0.60).opacity(0.32)
    }

    var shadow: Color {
        isDark
            ? Color.black.opacity(0.32)
            : Color(red: 0.26, green: 0.20, blue: 0.14).opacity(0.08)
    }
}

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
    @State private var contentHeight: CGFloat = 460
    @State private var bottomSafeAreaInset: CGFloat = 0
    @State private var isDraggingBrightness = false
    @Namespace private var tabNamespace

    private let minFontSize = GlobalSettings.readerFontSizeRange.lowerBound
    private let maxFontSize = GlobalSettings.readerFontSizeRange.upperBound

    private var currentResolution: ReaderBackgroundResolution {
        settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: readerTheme)
    }

    private var isDarkPanel: Bool {
        if let custom = currentResolution.customBackground {
            return custom.isDark
        }
        return currentResolution.theme == .night
    }

    private var palette: ReaderPanelPalette {
        ReaderPanelPalette(isDark: isDarkPanel)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerArea
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 12)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        switch selectedTab {
                        case .theme:
                            themeTabContent
                        case .text:
                            textTabContent
                        case .layout:
                            layoutTabContent
                        case .paging:
                            pagingTabContent
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                    .animation(.easeOut(duration: 0.18), value: selectedTab)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 330)

                bottomActionRow
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, max(bottomSafeAreaInset, 14) + 4)
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ReaderQuickPanelContentHeightKey.self,
                        value: proxy.size.height
                    )
                }
            )
            .onPreferenceChange(ReaderQuickPanelContentHeightKey.self) { height in
                guard height > 0 else { return }
                contentHeight = height
            }
            .frame(maxWidth: DSLayout.readableCompactWidth, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .top)
            .background(panelSurface)
            .ignoresSafeArea(.container, edges: .bottom)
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
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ReaderQuickPanelSafeAreaBottomKey.self,
                    value: proxy.safeAreaInsets.bottom
                )
            }
        }
        .onPreferenceChange(ReaderQuickPanelSafeAreaBottomKey.self) {
            bottomSafeAreaInset = $0
        }
        .presentationDetents(
            backgroundEditor == nil
                ? [.height(max(360, min(contentHeight - bottomSafeAreaInset, 540)))]
                : [.large]
        )
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(28)
        .presentationBackground(.clear)
        .presentationBackgroundInteraction(.enabled)
    }

    // MARK: - Surface

    private var panelSurface: some View {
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

    // MARK: - Header & Segmented Tab Bar

    private var headerArea: some View {
        VStack(spacing: 12) {
            Capsule()
                .fill(palette.textSecondary.opacity(0.38))
                .frame(width: 40, height: 4.5)
                .accessibilityHidden(true)

            Text("阅读设置")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.textPrimary)

            segmentedTabBar
        }
    }

    private var segmentedTabBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(ReaderPanelTab.allCases.enumerated()), id: \.element.id) { index, tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.controlFill)
                                    .overlay(
                                        Capsule()
                                            .stroke(palette.accent.opacity(0.38), lineWidth: 0.8)
                                    )
                                    .shadow(color: palette.shadow, radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "readerPanelActiveTab", in: tabNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                if index < ReaderPanelTab.allCases.count - 1 {
                    Rectangle()
                        .fill(palette.divider)
                        .frame(width: 0.75, height: 14)
                        .opacity(isSelected || selectedTab == ReaderPanelTab.allCases[index + 1] ? 0 : 1)
                }
            }
        }
        .padding(4)
        .background(palette.recessedWell, in: Capsule())
        .overlay(
            Capsule()
                .stroke(palette.controlBorder.opacity(0.6), lineWidth: 0.6)
        )
    }

    // MARK: - Tab 1: 主题

    private var themeTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            readingBackgroundSection
            fontSizeSection
            brightnessSection
        }
    }

    private var readingBackgroundSection: some View {
        let resolution = currentResolution
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("阅读背景")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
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
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .background(palette.recessedWell, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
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
            settings.appearanceBindReaderTheme = false
            settings.setReaderDarkMode(background == .night, deviceIsDark: colorScheme == .dark)
            if background != .night {
                settings.readerCustomBackgroundID = nil
            }
            readerTheme = background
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
        let cardWidth: CGFloat = 62
        let cardHeight: CGFloat = 78
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                shape.fill(fill)

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cardWidth, height: cardHeight)
                        .clipped()
                }

                // Minimal text lines evoking a real paper page.
                VStack(alignment: .leading, spacing: 5.5) {
                    Capsule().fill(lineColor.opacity(image == nil ? 0.30 : 0.45)).frame(width: 38, height: 3.5)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.24 : 0.38)).frame(width: 32, height: 3.5)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.20 : 0.32)).frame(width: 36, height: 3.5)
                    Capsule().fill(lineColor.opacity(image == nil ? 0.16 : 0.26)).frame(width: 24, height: 3.5)
                }
                .padding(.leading, 11)
                .padding(.top, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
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
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                .lineLimit(1)
                .frame(width: cardWidth)
        }
    }

    private var addBackgroundCard: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            backgroundEditor = .new
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    shape.fill(palette.controlFill)
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(width: 62, height: 78)
                .overlay(
                    shape.strokeBorder(
                        palette.controlBorder,
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                )

                Text("自定义")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(localized("自定義"))
    }

    private var fontSizeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("字号")

            HStack(spacing: 0) {
                fontSizeButton(delta: -1, size: 15, isPrimary: false)

                Spacer(minLength: 8)

                Text("\(Int(fontSize))pt")
                    .font(.system(size: 17, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.textPrimary)

                Spacer(minLength: 8)

                fontSizeButton(delta: 1, size: 20, isPrimary: true)
            }
            .padding(5)
            .background(palette.recessedWell, in: Capsule())
            .overlay(
                Capsule()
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
        Button {
            adjustFontSize(delta)
        } label: {
            Text("A")
                .font(.system(size: size, weight: isPrimary ? .semibold : .regular, design: .serif))
                .foregroundStyle(isPrimary ? palette.accent : palette.textPrimary)
                .frame(width: 82, height: 36)
                .background(palette.controlFill, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(palette.controlBorder.opacity(0.45), lineWidth: 0.6)
                )
                .shadow(color: palette.shadow, radius: 3, y: 1)
                .contentShape(Capsule())
        }
        .buttonStyle(PanelPressScaleStyle())
        .buttonRepeatBehavior(.enabled)
    }

    private var brightnessSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("亮度")
                Spacer()
                if isDraggingBrightness {
                    Text("\(Int((settings.readerBrightness * 100).rounded()))%")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(palette.accentSoftFill, in: Capsule())
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "sun.min")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textSecondary)

                WarmThinSlider(
                    value: Binding(
                        get: { settings.readerBrightness },
                        set: { value in
                            settings.followSystemBrightness = false
                            settings.readerBrightness = value
                        }
                    ),
                    range: 0.05...1.0,
                    trackFill: palette.recessedWell,
                    activeColor: palette.accent,
                    thumbColor: .white,
                    onEditingChanged: { editing in
                        withAnimation(.easeOut(duration: 0.16)) {
                            isDraggingBrightness = editing
                        }
                    }
                )

                Image(systemName: "sun.max")
                    .font(.system(size: 18))
                    .foregroundStyle(palette.textPrimary)
            }
            .padding(.horizontal, 4)
            .frame(height: 30)
        }
    }

    // MARK: - Tab 2: 文字

    private var textTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Reading style horizontal strip (terracotta styling)
            VStack(alignment: .leading, spacing: 8) {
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
                                title: styleTitle(style),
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
                                styleChip(
                                    title: styleTitle(style),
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
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if allowsUserSelectedReaderFont {
                VStack(alignment: .leading, spacing: 8) {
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
                        HStack {
                            Text(currentFontName)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(palette.controlFill, in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(palette.controlBorder, lineWidth: 0.75)
                        )
                    }
                }
            }

            // Bold toggle card
            panelCard {
                Toggle(isOn: $readerConfig.readerFontBold) {
                    Text("粗体文字")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                }
                .tint(palette.accent)
            }

            // Traditional / Simplified conversion
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("繁简转换")
                HStack(spacing: 6) {
                    ForEach(TextConversion.allCases, id: \.self) { mode in
                        let selected = settings.textConversion == mode
                        Button {
                            settings.textConversion = mode
                        } label: {
                            Text(mode.localizedTitle)
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(selected ? palette.accentSoftFill : palette.controlFill, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(selected ? palette.accent.opacity(0.6) : palette.controlBorder.opacity(0.5), lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func styleTitle(_ style: ReadingStyleChoice) -> String {
        if settings.readerReadingStyleID == style.id, settings.isReadingStyleModified {
            return String(format: localized("ReadingStyle.ModifiedFormat"), style.name)
        }
        return style.name
    }

    private func styleChip(
        title: String,
        selected: Bool,
        locked: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(selected ? palette.accent : palette.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(selected ? palette.accentSoftFill : palette.controlFill, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(selected ? palette.accent.opacity(0.75) : palette.controlBorder.opacity(0.6), lineWidth: selected ? 1.2 : 0.7)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var currentFontName: String {
        ReaderFontDisplayName.name(
            for: settings.selectedReaderFontPostScript,
            defaultName: localized(usesPublicationFontDefault ? "書籍預設字體" : "系統字體")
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

    // MARK: - Tab 3: 版式 (Live preview directly on the reading page above)

    private var layoutTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            panelCard {
                VStack(spacing: 12) {
                    layoutSliderRow(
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
                    layoutSliderRow(
                        title: "字间距",
                        valueText: String(format: "%.1f pt", readerConfig.letterSpacing),
                        value: Binding(
                            get: { Double(readerConfig.letterSpacing) },
                            set: { readerConfig.letterSpacing = CGFloat($0) }
                        ),
                        range: 0...12,
                        step: 0.5
                    )
                    rowDivider
                    layoutSliderRow(
                        title: "段间距",
                        valueText: String(format: "%.2f", readerConfig.paragraphSpacingMultiplier),
                        value: Binding(
                            get: { Double(readerConfig.paragraphSpacingMultiplier) },
                            set: { readerConfig.paragraphSpacingMultiplier = CGFloat($0) }
                        ),
                        range: 0.3...1.2,
                        step: 0.05
                    )
                    rowDivider
                    layoutSliderRow(
                        title: "首行缩进",
                        valueText: String(format: "%.1f 字", settings.readerFirstLineIndent),
                        value: Binding(
                            get: { Double(settings.readerFirstLineIndent) },
                            set: { settings.readerFirstLineIndent = CGFloat($0) }
                        ),
                        range: Double(ReaderFirstLineIndent.range.lowerBound)...Double(ReaderFirstLineIndent.range.upperBound),
                        step: Double(ReaderFirstLineIndent.step)
                    )
                }
            }

            panelCard {
                VStack(spacing: 12) {
                    layoutSliderRow(
                        title: "左右边距",
                        valueText: "\(Int(readerConfig.pageMarginH)) pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginH) },
                            set: { readerConfig.pageMarginH = CGFloat($0) }
                        ),
                        range: 0...60,
                        step: 1
                    )
                    rowDivider
                    layoutSliderRow(
                        title: "上边距",
                        valueText: "\(Int(readerConfig.pageMarginTop)) pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginTop) },
                            set: { readerConfig.pageMarginTop = CGFloat($0) }
                        ),
                        range: Double(ReaderVerticalMargin.range.lowerBound)...Double(ReaderVerticalMargin.range.upperBound),
                        step: 1
                    )
                    rowDivider
                    layoutSliderRow(
                        title: "下边距",
                        valueText: "\(Int(readerConfig.pageMarginBottom)) pt",
                        value: Binding(
                            get: { Double(readerConfig.pageMarginBottom) },
                            set: { readerConfig.pageMarginBottom = CGFloat($0) }
                        ),
                        range: Double(ReaderVerticalMargin.range.lowerBound)...Double(ReaderVerticalMargin.range.upperBound),
                        step: 1
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("对齐方式")
                HStack(spacing: 6) {
                    ForEach(ReaderBodyTextAlignment.allCases, id: \.self) { alignment in
                        let selected = settings.readerTextAlignment == alignment
                        Button {
                            settings.readerTextAlignment = alignment
                        } label: {
                            Text(localized(alignment.titleKey))
                                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 34)
                                .background(selected ? palette.accentSoftFill : palette.controlFill, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(selected ? palette.accent.opacity(0.6) : palette.controlBorder.opacity(0.5), lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func layoutSliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.accent)
            }
            WarmThinSlider(
                value: Binding(
                    get: { value.wrappedValue },
                    set: { newValue in
                        let stepped = (newValue / step).rounded() * step
                        value.wrappedValue = min(max(stepped, range.lowerBound), range.upperBound)
                    }
                ),
                range: range,
                trackFill: palette.recessedWell,
                activeColor: palette.accent,
                thumbColor: .white
            )
            .frame(height: 22)
        }
    }

    // MARK: - Tab 4: 翻页

    private var pagingTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("翻页方式")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(ReaderQuickPageTurnOption.allCases) { option in
                        let selected = pageTurnOption == option
                        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                        Button {
                            onSelectPageTurnOption(option)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: option.iconName)
                                    .font(.system(size: 13))
                                Text(localized(pageTurnTitleKey(for: option)))
                                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(selected ? palette.accent : palette.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(selected ? palette.accentSoftFill : palette.controlFill, in: shape)
                            .overlay(
                                shape.stroke(selected ? palette.accent.opacity(0.75) : palette.controlBorder.opacity(0.55), lineWidth: selected ? 1.2 : 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            panelCard {
                VStack(spacing: 10) {
                    Toggle(isOn: $settings.readerTapBothSidesNextPage) {
                        Text("全局翻页")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .tint(palette.accent)
                    rowDivider
                    Toggle(isOn: $settings.readerSwipeUpToExit) {
                        Text("上滑退出阅读")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .tint(palette.accent)
                    rowDivider
                    Toggle(isOn: $settings.readerPullDownToBookmark) {
                        Text("下拉加入书签")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .tint(palette.accent)

                    if settings.appearanceBindReaderTheme {
                        rowDivider
                        Toggle(
                            "跟随装置深浅色",
                            isOn: Binding(
                                get: { settings.readerFollowSystemTheme },
                                set: { applyFollowSystemAppearance($0) }
                            )
                        )
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textPrimary)
                        .tint(palette.accent)
                    }
                }
            }
        }
    }

    // MARK: - Bottom Action Row (mirroring the top font size bar)

    private var bottomActionRow: some View {
        HStack(spacing: 12) {
            Button(action: onStartAutoRead) {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12))
                    Text("自动阅读")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.actionFill, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(palette.controlBorder.opacity(0.65), lineWidth: 0.7)
                )
                .shadow(color: palette.shadow, radius: 5, y: 1.5)
            }
            .buttonStyle(PanelPressScaleStyle())

            Button(action: onCustomize) {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14))
                    Text("更多设置")
                        .font(.system(size: 15, weight: .medium))
                }
                .foregroundStyle(palette.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(palette.actionFill, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(palette.controlBorder.opacity(0.65), lineWidth: 0.7)
                )
                .shadow(color: palette.shadow, radius: 5, y: 1.5)
            }
            .buttonStyle(PanelPressScaleStyle())
        }
    }

    // MARK: - Reusable Layout Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.textSecondary)
            .padding(.leading, 2)
    }

    private func panelCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return content()
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(palette.controlFill.opacity(0.78), in: shape)
            .overlay(
                shape.stroke(palette.controlBorder.opacity(0.55), lineWidth: 0.65)
            )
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
        readerTheme = settings.wearReaderCustomBackground(
            background,
            over: readerTheme,
            deviceIsDark: colorScheme == .dark
        )
    }

    private func pageTurnTitleKey(for option: ReaderQuickPageTurnOption) -> String {
        option == .scroll && isVerticalWritingMode ? "右往左" : option.titleKey
    }
}

// MARK: - Custom Warm Thin Slider

private struct WarmThinSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let trackFill: Color
    let activeColor: Color
    let thumbColor: Color
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false

    private var fraction: CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let thumbSize: CGFloat = 22
            let trackWidth = max(width - thumbSize, 1)
            let thumbX = fraction * trackWidth

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackFill)
                    .frame(height: 4.5)

                Capsule()
                    .fill(activeColor)
                    .frame(width: max(thumbX + thumbSize * 0.5, 4.5), height: 4.5)

                Circle()
                    .fill(thumbColor)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: Color.black.opacity(0.16), radius: 3.5, y: 1.5)
                    .scaleEffect(isDragging ? 1.12 : 1.0)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let normalized = min(max((gesture.location.x - thumbSize * 0.5) / trackWidth, 0), 1)
                        value = range.lowerBound + Double(normalized) * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in
                        isDragging = false
                        onEditingChanged(false)
                    }
            )
            .animation(.spring(response: 0.18, dampingFraction: 0.8), value: isDragging)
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
            RoundedRectangle(cornerRadius: 14, style: .continuous)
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
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    selected ? Color(red: 0.78, green: 0.48, blue: 0.29) : DSColor.separator,
                    lineWidth: selected ? 2 : 1
                )
        )
        .shadow(color: DSColor.shadow, radius: 6, y: 1)
    }
}


private struct ReaderQuickPanelContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ReaderQuickPanelSafeAreaBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

#Preview() {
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
