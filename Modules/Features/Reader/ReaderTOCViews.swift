import SwiftUI
import UIKit
import YueduCoreTextTypography



// MARK: - Reader TOC Panel

private enum VerticalTOCLayout {
    static let columnWidth: CGFloat = 46
    static let textWidth: CGFloat = 24
    static let fontSize: CGFloat = 17
    static let glyphHeight: CGFloat = 21
    static let glyphSpacing: CGFloat = 0
    static let columnSpacing: CGFloat = 3
    static let topPadding: CGFloat = 20
    static let bottomPadding: CGFloat = 18
    static let selectedCornerRadius: CGFloat = 8
    static let selectedBarWidth: CGFloat = 3
}

private struct VerticalTOCText: View {
    let text: String
    var isSelected: Bool = false
    var maxCharacters: Int = 24

    private var chars: [String] {
        let cleaned = text
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")

        let raw = Array(cleaned)
        let limited = raw.count > maxCharacters
            ? Array(raw.prefix(maxCharacters - 1)) + ["\u{2026}"]
            : raw

        return limited.map(String.init)
    }

    var body: some View {
        VStack(spacing: VerticalTOCLayout.glyphSpacing) {
            ForEach(Array(chars.enumerated()), id: \.offset) { _, ch in
                glyph(ch)
            }
        }
        .frame(width: VerticalTOCLayout.textWidth, alignment: .top)
    }

    @ViewBuilder
    private func glyph(_ ch: String) -> some View {
        switch VerticalGlyphClassifier.classify(Character(ch)) {
        case .cjk(let s),
             .verticalPunctuation(let s):
            cjkGlyph(s)
        case .compressedPunctuation(let s):
            compressedGlyph(s)
        case .rotatedLatin(let s):
            rotatedLatinGlyph(s)
        case .uprightLatin(let s):
            cjkGlyph(s)
        }
    }

    private func cjkGlyph(_ s: String) -> some View {
        Text(s)
            .font(DSFont.fixed(size: VerticalTOCLayout.fontSize, weight: .semibold))
            .frame(width: VerticalTOCLayout.textWidth, height: VerticalTOCLayout.glyphHeight)
    }

    private func compressedGlyph(_ s: String) -> some View {
        Text(s)
            .font(DSFont.fixed(size: VerticalTOCLayout.fontSize * 0.82, weight: .semibold))
            .frame(
                width: VerticalTOCLayout.textWidth,
                height: VerticalTOCLayout.glyphHeight * 0.55,
                alignment: .topTrailing
            )
            .offset(x: 3, y: -2)
    }

    private func rotatedLatinGlyph(_ s: String) -> some View {
        Text(s)
            .font(DSFont.fixed(size: 12, weight: .semibold))
            .rotationEffect(.degrees(90))
            .frame(width: VerticalTOCLayout.textWidth, height: VerticalTOCLayout.glyphHeight)
    }
}

/// 目錄's mark on a chapter that is not cached yet (回饋 #88): reading it needs the network.
/// The title keeps its full contrast; the row itself tells VoiceOver (`accessibilityValue`).
private struct TOCUncachedMark: View {
    var body: some View {
        Image(systemName: "icloud")
            .font(DSFont.fixed(size: 13))
            .foregroundStyle(DSColor.textSecondary)
            .accessibilityHidden(true)
    }
}

private struct VerticalTOCColumn: View {
    let title: String
    let page: Int
    let isSelected: Bool
    let showsPageNumber: Bool
    let isUncached: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                VerticalTOCText(
                    text: title,
                    isSelected: isSelected,
                    maxCharacters: 24
                )
                .foregroundStyle(isSelected ? DSColor.accent : DSColor.textPrimary)
                .frame(width: VerticalTOCLayout.textWidth, alignment: .top)
                .frame(maxHeight: .infinity, alignment: .top)

                Spacer(minLength: 8)

                if showsPageNumber {
                    Text("\(page)")
                        .font(DSFont.fixed(size: 15, weight: .regular))
                        .foregroundStyle(isSelected ? DSColor.textPrimary : DSColor.textSecondary)
                }

                if isUncached {
                    TOCUncachedMark()
                }
            }
            .frame(width: VerticalTOCLayout.columnWidth, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, VerticalTOCLayout.topPadding)
            .padding(.bottom, VerticalTOCLayout.bottomPadding)
            .background {
                if isSelected {
                    RoundedRectangle(
                        cornerRadius: VerticalTOCLayout.selectedCornerRadius,
                        style: .continuous
                    )
                    .fill(isSelected ? Color.primary.opacity(0.07) : Color.clear)
                }
            }
            .overlay(alignment: .leading) {
                if isSelected {
                    Rectangle()
                        .fill(DSColor.accent)
                        .frame(width: VerticalTOCLayout.selectedBarWidth)
                }
            }
            .clipShape(
                RoundedRectangle(
                    cornerRadius: VerticalTOCLayout.selectedCornerRadius,
                    style: .continuous
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityValue(isUncached ? localized("未下載") : "")
    }
}

private struct VerticalTOCView: View {
    let chapters: [BookChapter]
    let currentIndex: Int
    let currentChapterID: UUID?
    let pageOffsets: [UUID: Int]
    let showsPageNumbers: Bool
    let uncachedChapterIndexes: Set<Int>
    let order: ChapterListOrder
    let onSelectChapter: (BookChapter) -> Void

    @State private var didInitialTOCScroll = false

    /// Right to left: the columns run the other way from `chapters`, which is already in the
    /// reader's 正序／倒序.
    private var reversedChapters: ReversedCollection<[BookChapter]> {
        chapters.reversed()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: VerticalTOCLayout.columnSpacing) {
                    ForEach(reversedChapters) { chapter in
                        let pageNumber: Int = {
                            if let offset = pageOffsets[chapter.id] {
                                return offset + 1
                            }
                            return chapter.index + 1
                        }()
                        VerticalTOCColumn(
                            title: chapter.title,
                            page: pageNumber,
                            isSelected: chapter.id == currentChapterID,
                            showsPageNumber: showsPageNumbers,
                            isUncached: uncachedChapterIndexes.contains(chapter.index)
                        ) {
                            onSelectChapter(chapter)
                        }
                        .id(chapter.index)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
            }
            .onAppear {
                guard !didInitialTOCScroll else { return }
                didInitialTOCScroll = true

                if let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: chapters) {
                    proxy.scrollTo(row, anchor: .trailing)
                }
            }
            // Switching 正序／倒序 moves the current chapter to the other end; follow it.
            .onChange(of: order) {
                if let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: chapters) {
                    proxy.scrollTo(row, anchor: .trailing)
                }
            }
        }
    }
}

/// Which row a 目錄 scrolls to: the current chapter, by the `BookChapter.index` each row is
/// `.id`'d with, so it is the same row in 正序 and 倒序. Nil when the shown list does not have it
/// (a search that filtered it out, a chapter missing from the 目錄).
enum ReaderTOCScrollTarget {
    static func row(currentIndex: Int, in shown: [BookChapter]) -> Int? {
        shown.contains(where: { $0.index == currentIndex }) ? currentIndex : nil
    }
}

/// The rows a 目錄 shows: the chapters in the reader's 正序／倒序, narrowed to the titles that
/// contain the search query. One call is one pass over the 目錄, one match per chapter; the view
/// calls it once per body and hands the result down. It used to be a computed property read by
/// every row's separator check, a full ICU search of the 目錄 per row per keystroke, which held
/// a long online 目錄's main thread past the watchdog (Crashlytics 629731e7).
enum ReaderTOCFilter {
    static func shown(
        _ chapters: [BookChapter],
        order: ChapterListOrder,
        query rawQuery: String,
        matches: (_ title: String, _ query: String) -> Bool = { $0.localizedCaseInsensitiveContains($1) }
    ) -> [BookChapter] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let ordered = order.arranged(chapters, level: \.level)
        guard !query.isEmpty else { return ordered }
        return ordered.filter { matches($0.title, query) }
    }
}

/// 閱讀器目錄面板。
///
/// 只有目錄——書籤與重點在 `ReaderBookmarkListView`。原本三者共用一個分段控制，
/// 但目錄本來就由工具列的目錄鈕進入、書籤由書籤鈕進入，分段控制只是把兩個入口
/// 再混回同一個畫面；拆開後目錄頂端讓給原生搜尋列，一直顯示。
///
/// The app's one 目錄 (maintainer, 2026-11-12: 「現在有兩條目錄路徑」): the reader's, and the one
/// a detail page's 目錄 opens, which had a list of its own (`BookDetailChapterListSheet`). Its
/// rows are spaced and set as that list's were, which the maintainer liked; what each place
/// says differently is a parameter: the bar's title and how it closes, the line over the list,
/// what ends a row.
struct ReaderTOCDrawerTheme: Equatable {
    let background: Color
    let primaryText: Color
    let secondaryText: Color
    let accent: Color
    let colorScheme: ColorScheme
}

private struct SingleLineScrollableTitle: View {
    let text: String
    let font: Font
    let weight: Font.Weight
    let color: Color
    var onTap: (() -> Void)? = nil

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
                .font(font)
                .fontWeight(weight)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(font)
                    .fontWeight(weight)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onTap?()
                    }
            }
        }
    }
}

struct ReaderTOCView: View, @MainActor Equatable {
    static func == (lhs: ReaderTOCView, rhs: ReaderTOCView) -> Bool {
        lhs.chapters.count == rhs.chapters.count
            && lhs.chapters.first?.id == rhs.chapters.first?.id
            && lhs.chapters.last?.id == rhs.chapters.last?.id
            && lhs.chapterCacheKey == rhs.chapterCacheKey
            && lhs.bookTitle == rhs.bookTitle
            && lhs.bookID == rhs.bookID
            && lhs.currentPage == rhs.currentPage
            && lhs.totalPages == rhs.totalPages
            && lhs.tocLayoutMode == rhs.tocLayoutMode
            && lhs.pageOffsets == rhs.pageOffsets
            && lhs.showsPageNumbers == rhs.showsPageNumbers
            && lhs.currentIndex == rhs.currentIndex
            && lhs.currentChapterID == rhs.currentChapterID
            && lhs.uncachedChapterIndexes == rhs.uncachedChapterIndexes
            && lhs.lockedChapterIndexes == rhs.lockedChapterIndexes
            && lhs.closing == rhs.closing
            && lhs.accessory == rhs.accessory
            && lhs.showsChapterCount == rhs.showsChapterCount
            && lhs.drawerTheme == rhs.drawerTheme
            && lhs.drawerTopInset == rhs.drawerTopInset
            && lhs.drawerBottomInset == rhs.drawerBottomInset
            && lhs.isPresented == rhs.isPresented
    }
    /// How the page is left: the reader's ✓ at the trailing end, or a detail page's ✕ at the
    /// leading end, as each had it.
    enum Closing {
        case done
        case close
    }

    /// What ends a row, after its page number where it has one.
    enum Accessory {
        case none
        /// Opens the reader at the chapter.
        case disclosure
        /// Plays the chapter, as an episode row in Podcasts.
        case play
    }

    let chapters: [BookChapter]
    /// The bar's title: the book's in the reader, 目錄 from a detail page.
    let bookTitle: String
    /// Whose 正序／倒序 to read and save.
    let bookID: UUID?
    let currentPage: Int
    let totalPages: Int
    let tocLayoutMode: TOCLayoutMode
    let pageOffsets: [UUID: Int]
    let showsPageNumbers: Bool
    let currentIndex: Int
    let currentChapterID: UUID?
    /// An online book's chapters that are not cached yet, by `BookChapter.index`; empty for
    /// a local book, which has nothing to fetch.
    let uncachedChapterIndexes: Set<Int>
    /// Chapters the source sells, by `BookChapter.index`: a lock, and 付費章節 for VoiceOver.
    var lockedChapterIndexes: Set<Int> = []
    var closing = Closing.done
    var accessory = Accessory.none
    /// 「共 415 章」 over the list, where no page count is shown.
    var showsChapterCount = false
    var chapterCacheKey: String = ""
    var drawerTheme: ReaderTOCDrawerTheme? = nil
    var drawerTopInset: CGFloat = 0
    var drawerBottomInset: CGFloat = 0
    let onSelectChapter: (BookChapter) -> Void

    @Binding var isPresented: Bool

    @State private var searchText = ""
    @State private var isDrawerSearchVisible = false
    @State private var chosenOrder: ChapterListOrder?

    private var orderBinding: Binding<ChapterListOrder> {
        ChapterListOrder.binding(chosen: $chosenOrder, for: bookID)
    }

    private var order: ChapterListOrder { orderBinding.wrappedValue }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        // Once per body: everything below reads this list, never the filter itself.
        let shown = ReaderTOCFilter.shown(chapters, order: order, query: searchText)
        if let drawerTheme {
            drawerBody(shown: shown, theme: drawerTheme)
        } else {
            NavigationStack {
            content(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(bookTitle)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    if closing == .close {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                isPresented = false
                            } label: {
                                Label(localized("關閉"), systemImage: "xmark")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        ChapterListOrderMenu(order: orderBinding)
                    }
                    if closing == .done {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                isPresented = false
                            } label: {
                                Image(systemName: "checkmark")
                            }
                            .accessibilityLabel(localized("完成"))
                        }
                    }
                }
                // 兩種版面都固定顯示搜尋列。目錄一打開就捲到目前章節，`.automatic`
                // 的搜尋列跟著捲動收起來，要拉回最頂端才找得到（回饋 #46）；直排的
                // 水平欄位本來就沒有垂直捲動能把它拉出來。
                .searchable(
                    text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: localized("搜索章節")
                )
                .background(PageBackgroundView(scope: .settings).ignoresSafeArea())
                .pageBackgroundToolbar(for: .settings)
            }
        }
    }

    @ViewBuilder
    private func drawerBody(shown: [BookChapter], theme: ReaderTOCDrawerTheme) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: DSSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bookTitle.isEmpty ? localized("目錄") : bookTitle)
                        .font(DSFont.headline)
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Text(String(format: localized("共 %d 章"), chapters.count))
                        .font(DSFont.caption)
                        .foregroundStyle(theme.secondaryText)
                }

                Spacer(minLength: DSSpacing.xs)

                Button {
                    withAnimation(DSAnimation.fast) {
                        orderBinding.wrappedValue = order == .ascending ? .descending : .ascending
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(localized("切換正序倒序"))

                Button {
                    withAnimation(DSAnimation.fast) {
                        isDrawerSearchVisible.toggle()
                        if !isDrawerSearchVisible {
                            searchText = ""
                        }
                    }
                } label: {
                    Image(systemName: isDrawerSearchVisible ? "xmark" : "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(localized("搜索章節"))
            }
            .padding(.horizontal, DSSpacing.md)
            .padding(.top, drawerTopInset > 0 ? drawerTopInset : DSSpacing.sm)
            .padding(.bottom, DSSpacing.sm)

            if isDrawerSearchVisible {
                HStack(spacing: DSSpacing.xs) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.secondaryText)
                    TextField(localized("搜索章節"), text: $searchText)
                        .font(DSFont.subheadline)
                        .foregroundStyle(theme.primaryText)
                        .tint(theme.accent)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(theme.secondaryText)
                        }
                    }
                }
                .padding(.horizontal, DSSpacing.sm)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                        .fill(theme.primaryText.opacity(0.08))
                )
                .padding(.horizontal, DSSpacing.md)
                .padding(.bottom, DSSpacing.sm)
            }

            Rectangle()
                .fill(theme.primaryText.opacity(0.10))
                .frame(height: 0.5)

            content(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.colorScheme, theme.colorScheme)
    }

    @ViewBuilder
    private func content(_ shown: [BookChapter]) -> some View {
        if tocLayoutMode == .verticalRTLColumns {
            verticalContent(shown)
        } else {
            horizontalContent(shown)
        }
    }

    @ViewBuilder
    private func verticalContent(_ shown: [BookChapter]) -> some View {
        if shown.isEmpty {
            noMatchesView
        } else {
            VStack(spacing: 0) {


                VerticalTOCView(
                    chapters: shown,
                    currentIndex: currentIndex,
                    currentChapterID: currentChapterID,
                    pageOffsets: pageOffsets,
                    showsPageNumbers: showsPageNumbers,
                    uncachedChapterIndexes: uncachedChapterIndexes,
                    order: order,
                    onSelectChapter: selectChapter
                )
            }
        }
    }

    private var pageCountText: some View {
        Text(String(format: localized("第 %d 頁（共 %d 頁）"), currentPage + 1, totalPages))
            .font(DSFont.fixed(size: 14))
            .foregroundStyle(drawerTheme?.secondaryText ?? DSColor.textPrimary)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func horizontalContent(_ shown: [BookChapter]) -> some View {
        if shown.isEmpty {
            noMatchesView
        } else {
            tocList(shown)
        }
    }

    private var noMatchesView: some View {
        UnavailableSearchView(text: searchText)
    }

    private func pageNumber(for chapter: BookChapter) -> Int {
        if let offset = pageOffsets[chapter.id] {
            return offset + 1
        }
        return chapter.index + 1
    }

    @ViewBuilder
    private func tocList(_ shown: [BookChapter]) -> some View {
        fastTOCList(shown, theme: drawerTheme)
    }

    private func fastTOCList(_ shown: [BookChapter], theme: ReaderTOCDrawerTheme?) -> some View {
        let header = (showsChapterCount && !isSearching)
            ? String(format: localized("共 %d 章"), chapters.count)
            : nil
        let targetID = isSearching ? nil : ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: shown)
        let selectedRowColor: UIColor = theme.map { UIColor($0.accent).withAlphaComponent(0.14) }
            ?? UIColor(DSColor.textPrimary).withAlphaComponent(DSLayout.tocCurrentRowOpacity)
        let separatorColor: UIColor = theme.map { UIColor($0.primaryText.opacity(0.10)) }
            ?? .separator
        return FastTOCTableView(
            chapters: shown,
            headerTitle: header,
            currentIndex: currentIndex,
            targetChapterIndex: targetID,
            isPresented: isPresented,
            order: order,
            bottomInset: drawerBottomInset,
            selectedRowColor: selectedRowColor,
            separatorColor: separatorColor,
            isCurrent: { isCurrent($0) },
            rowContent: { chapter in
                chapterRowLabel(chapter)
            },
            onSelect: { chapter in
                selectChapter(chapter)
            }
        )
    }

    private func legacyTOCList(_ shown: [BookChapter]) -> some View {
        ScrollViewReader { proxy in
                List {
                    Section {
                        ForEach(shown) { chapter in
                            chapterRow(chapter)
                        }
                    } header: {
                        if showsChapterCount, !isSearching {
                            Text(String(format: localized("共 %d 章"), chapters.count))
                        }
                    }
                }
                .softScrollEdges()
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, 0, for: .scrollContent)
                .contentMargins(.bottom, drawerBottomInset, for: .scrollContent)
                .onAppear {
                    guard !isSearching,
                          let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: shown)
                    else { return }
                    proxy.scrollTo(row, anchor: .center)
                }
                .onChange(of: currentIndex) {
                    guard isPresented, !isSearching,
                          let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: shown)
                    else { return }
                    proxy.scrollTo(row, anchor: .center)
                }
                .onChange(of: isPresented) { _, presented in
                    guard presented, !isSearching,
                          let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: shown)
                    else { return }
                    proxy.scrollTo(row, anchor: .center)
                }
                .onChange(of: order) {
                    guard let row = ReaderTOCScrollTarget.row(currentIndex: currentIndex, in: shown)
                    else { return }
                    proxy.scrollTo(row, anchor: .center)
                }
        }
    }

    private func selectChapter(_ chapter: BookChapter) {
        onSelectChapter(chapter)
        // Drawer dismissal and navigation are sequenced by its owner.
        if drawerTheme == nil { isPresented = false }
    }

    /// One row, set as a detail page's 目錄 was (maintainer, 2026-11-12): the title in body
    /// text, a hairline between rows. Spaced as a List spaces its rows (2026-11-18).
    private func chapterRow(_ chapter: BookChapter) -> some View {
        let isLocked = lockedChapterIndexes.contains(chapter.index)
        let isUncached = uncachedChapterIndexes.contains(chapter.index)
        return Button {
            selectChapter(chapter)
        } label: {
            chapterRowLabel(chapter)
        }
        // The list's own row: its height, its insets, the whole row the button (maintainer,
        // 2026-11-18: the rows' own padding stood them too far apart).
        .accessibilityValue([isLocked ? localized("付費章節") : nil, isUncached ? localized("未下載") : nil]
            .compactMap { $0 }.joined(separator: "，"))
        .accessibilityAddTraits(isCurrent(chapter) ? .isSelected : [])
        .listRowBackground(
            // Where reading stands: a quiet ground behind the row, inside the list's margins.
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .fill(
                    isCurrent(chapter)
                        ? (drawerTheme?.accent.opacity(0.14) ?? DSColor.textPrimary.opacity(DSLayout.tocCurrentRowOpacity))
                        : Color.clear
                )
                .padding(.horizontal, DSSpacing.sm)
        )
        .listRowSeparatorTint(drawerTheme.map { $0.primaryText.opacity(0.10) })
        .id(chapter.index)
    }

    private func chapterRowLabel(_ chapter: BookChapter) -> some View {
        let isLocked = lockedChapterIndexes.contains(chapter.index)
        let isUncached = uncachedChapterIndexes.contains(chapter.index)
        let current = isCurrent(chapter)
        let primaryColor = drawerTheme.map { current ? $0.accent : $0.primaryText } ?? DSColor.textPrimary
        let secondaryColor = drawerTheme?.secondaryText ?? DSColor.textSecondary
        return HStack(spacing: 6) {
                if chapter.level > 0 {
                    Color.clear
                        .frame(width: max(0, CGFloat(chapter.level) * DSSpacing.lg - 6))
                }

                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    SingleLineScrollableTitle(
                        text: chapter.title,
                        font: chapter.level == 0 ? DSFont.body : DSFont.subheadline,
                        weight: drawerTheme != nil && current ? .semibold : .regular,
                        color: primaryColor,
                        onTap: {
                            selectChapter(chapter)
                        }
                    )

                    // The source's 更新時間, verbatim; a row without one takes no extra line.
                    if let updateTime = chapter.updateTime {
                        Text(updateTime)
                            .font(DSFont.caption)
                            .foregroundStyle(secondaryColor)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.warning)
                        .accessibilityHidden(true)
                }

                if isUncached {
                    TOCUncachedMark()
                }

                if drawerTheme != nil && current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(drawerTheme?.accent ?? DSColor.accent)
                }

                switch accessory {
                case .none:
                    EmptyView()
                case .disclosure:
                    Image(systemName: "chevron.right")
                        .font(DSFont.caption.weight(.semibold))
                        .foregroundStyle(DSColor.textTertiary)
                        .accessibilityHidden(true)
                case .play:
                    Image(systemName: "play.circle")
                        .font(DSFont.title3)
                        .foregroundStyle(DSColor.textSecondary)
                        .accessibilityHidden(true)
                }
            }
    }

    /// The chapter being read: by its id in the reader, whose 目錄 can name one spine item more
    /// than once; by its place where only that is known (a detail page).
    private func isCurrent(_ chapter: BookChapter) -> Bool {
        if let currentChapterID { return chapter.id == currentChapterID }
        return currentIndex >= 0 && chapter.index == currentIndex
    }
}

extension ReaderTOCView {
    /// A detail page's 目錄: a book source's chapters as they stand, each at its place in the
    /// list (the place `onSelect` is given, in 倒序 too), under the title 目錄 with ✕ to close.
    /// - Parameter current: the place reading stands at, when the page knows it.
    init(detailChapters refs: [OnlineChapterRef], bookID: UUID?, current: Int? = nil, accessory: Accessory,
         isPresented: Binding<Bool>, onSelect: @escaping (_ offset: Int) -> Void) {
        self.init(
            chapters: Self.entries(refs), bookTitle: localized("目錄"), bookID: bookID,
            currentPage: 0, totalPages: 0, tocLayoutMode: .horizontalList, pageOffsets: [:], showsPageNumbers: false,
            currentIndex: current ?? -1, currentChapterID: nil, uncachedChapterIndexes: [],
            lockedChapterIndexes: Set(refs.indices.filter { refs[$0].isVip || refs[$0].isPay }),
            closing: .close, accessory: accessory, showsChapterCount: true,
            onSelectChapter: { onSelect($0.index) }, isPresented: isPresented
        )
    }

    /// A source's chapters as 目錄 rows: each keeps its own id, takes its place in the list as
    /// its index, and reads 「第 N 章」 where the source left its title empty. Values only, so
    /// off the main actor the view is on.
    nonisolated static func entries(_ refs: [OnlineChapterRef]) -> [BookChapter] {
        refs.enumerated().map { offset, ref in
            BookChapter(id: ref.id, index: offset, title: BookDetailChapterTitle.display(ref, offset: offset), content: "")
        }
    }
}

#Preview("目錄") {
    ReaderTOCView(
        chapters: [
            BookChapter(index: 0, title: "第一章 序幕", content: ""),
            BookChapter(index: 1, title: "第二章 啟程", content: ""),
            BookChapter(index: 2, title: "第三章 抉擇", content: ""),
        ],
        bookTitle: "範例書名",
        bookID: nil,
        currentPage: 1,
        totalPages: 240,
        tocLayoutMode: .horizontalList,
        pageOffsets: [:],
        showsPageNumbers: true,
        currentIndex: 0,
        currentChapterID: nil,
        uncachedChapterIndexes: [],
        onSelectChapter: { _ in },
        isPresented: .constant(true)
    )
}

#Preview("目錄・線上書更新時間") {
    ReaderTOCView(
        chapters: [
            BookChapter(index: 0, title: "第一卷 風起", content: ""),
            BookChapter(index: 1, title: "第一章 序幕", content: "", updateTime: "第一卷 | 2026-10-01 08:00"),
            BookChapter(index: 2, title: "第二章 啟程：一個長到要換行才放得下的章節標題", content: "",
                        updateTime: "第一卷 | 2026-10-02 08:00"),
            BookChapter(index: 3, title: "第三章 抉擇", content: ""),
        ],
        bookTitle: "範例書名",
        bookID: nil,
        currentPage: 0,
        totalPages: 0,
        tocLayoutMode: .horizontalList,
        pageOffsets: [:],
        showsPageNumbers: false,
        currentIndex: 1,
        currentChapterID: nil,
        uncachedChapterIndexes: [2, 3],
        onSelectChapter: { _ in },
        isPresented: .constant(true)
    )
}

#Preview("目錄・直排未快取") {
    ReaderTOCView(
        chapters: [
            BookChapter(index: 0, title: "第一章 序幕", content: ""),
            BookChapter(index: 1, title: "第二章 啟程", content: ""),
            BookChapter(index: 2, title: "第三章 抉擇", content: ""),
            BookChapter(index: 3, title: "第四章 歸途", content: ""),
        ],
        bookTitle: "範例書名",
        bookID: nil,
        currentPage: 0,
        totalPages: 0,
        tocLayoutMode: .verticalRTLColumns,
        pageOffsets: [:],
        showsPageNumbers: false,
        currentIndex: 1,
        currentChapterID: nil,
        uncachedChapterIndexes: [2, 3],
        onSelectChapter: { _ in },
        isPresented: .constant(true)
    )
}

/// 倒序 with volumes: each volume stays above its own chapters, the volumes run last to first.
#Preview("目錄・倒序分卷") {
    let bookID = UUID()
    ChapterListOrder.store(.descending, for: bookID)
    return ReaderTOCView(
        chapters: [
            BookChapter(index: 0, title: "第一卷 風起", content: ""),
            BookChapter(index: 1, title: "第一章 序幕", content: "", level: 1),
            BookChapter(index: 2, title: "第二章 啟程", content: "", level: 1),
            BookChapter(index: 3, title: "第二卷 雲湧", content: ""),
            BookChapter(index: 4, title: "第三章 抉擇", content: "", level: 1),
            BookChapter(index: 5, title: "第四章 歸途", content: "", level: 1),
        ],
        bookTitle: "範例書名",
        bookID: bookID,
        currentPage: 0,
        totalPages: 0,
        tocLayoutMode: .horizontalList,
        pageOffsets: [:],
        showsPageNumbers: false,
        currentIndex: 2,
        currentChapterID: nil,
        uncachedChapterIndexes: [],
        onSelectChapter: { _ in },
        isPresented: .constant(true)
    )
}


@MainActor
private struct FastTOCTableView<RowContent: View>: UIViewRepresentable {
    let chapters: [BookChapter]
    let headerTitle: String?
    let currentIndex: Int
    let targetChapterIndex: Int?
    let isPresented: Bool
    let order: ChapterListOrder
    let bottomInset: CGFloat
    let selectedRowColor: UIColor
    let separatorColor: UIColor
    let isCurrent: @MainActor (BookChapter) -> Bool
    let rowContent: @MainActor (BookChapter) -> RowContent
    let onSelect: @MainActor (BookChapter) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITableView {
        let tableView = UITableView(frame: .zero, style: .plain)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .singleLine
        tableView.separatorColor = separatorColor
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        tableView.estimatedRowHeight = 46
        tableView.rowHeight = UITableView.automaticDimension
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        tableView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "tocRow")
        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator
        return tableView
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        let coord = context.coordinator
        let wasPresented = coord.lastPresented
        let oldOrder = coord.lastOrder
        let dataChanged =
            coord.parent.chapters.count != chapters.count
            || coord.parent.chapters.first?.id != chapters.first?.id
            || coord.parent.chapters.last?.id != chapters.last?.id
            || coord.parent.currentIndex != currentIndex
            || coord.parent.headerTitle != headerTitle
            || oldOrder != order

        coord.parent = self
        coord.lastPresented = isPresented
        coord.lastOrder = order
        tableView.separatorColor = separatorColor

        if abs(tableView.contentInset.bottom - bottomInset) > 0.5 {
            tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
            tableView.verticalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }

        if dataChanged {
            tableView.reloadData()
        }

        let becamePresented = isPresented && !wasPresented
        let orderChanged = isPresented && oldOrder != order
        if (becamePresented || orderChanged || (!coord.didInitialScroll && !chapters.isEmpty)),
           let targetChapterIndex,
           let row = chapters.firstIndex(where: { $0.index == targetChapterIndex }) {
            coord.didInitialScroll = true
            let indexPath = IndexPath(row: row, section: 0)
            DispatchQueue.main.async {
                guard indexPath.row < tableView.numberOfRows(inSection: 0) else { return }
                tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: FastTOCTableView
        var lastPresented = false
        var lastOrder: ChapterListOrder?
        var didInitialScroll = false

        init(_ parent: FastTOCTableView) {
            self.parent = parent
            self.lastOrder = parent.order
        }

        func numberOfSections(in tableView: UITableView) -> Int { 1 }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.chapters.count
        }

        func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            parent.headerTitle
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "tocRow", for: indexPath)
            let chapter = parent.chapters[indexPath.row]
            let selected = parent.isCurrent(chapter)
            cell.backgroundColor = .clear
            cell.contentConfiguration = UIHostingConfiguration {
                parent.rowContent(chapter)
            }
            .margins(.horizontal, 16)
            .margins(.vertical, 10)
            var bg = UIBackgroundConfiguration.clear()
            bg.backgroundColor = selected ? parent.selectedRowColor : .clear
            bg.cornerRadius = DSRadius.md
            bg.backgroundInsets = NSDirectionalEdgeInsets(top: 1, leading: DSSpacing.sm, bottom: 1, trailing: DSSpacing.sm)
            cell.backgroundConfiguration = bg
            return cell
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            let chapter = parent.chapters[indexPath.row]
            parent.onSelect(chapter)
        }
    }
}
