import Combine
import SwiftUI

/// 第一版独立「發現」页：替代原資源庫 Tab，直接按书源浏览发现分类，单分类按需加载。
struct SourceDiscoverRootView: View {
    @ObservedObject var browser: BrowserState
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject private var store: BookStore
    @ObservedObject private var sourceStore = BookSourceStore.shared

    @State private var path = NavigationPath()
    @State private var exploreSources: [BookSource] = []
    @State private var selectedSourceURL: String = UserDefaults.standard.string(forKey: Self.lastSourceURLKey) ?? ""
    @State private var showsSourcePicker = false
    @State private var showsGlobalSearch = false
    @State private var showsFilterSheet = false
    @State private var showsLogin = false
    @State private var browserEntry: BrowserEntryPresentation?

    private static let lastSourceURLKey = "discover.v1.lastSelectedSourceURL"

    private struct BrowserEntryPresentation: Identifiable {
        let id = UUID()
        let entry: BrowserEntry
    }

    private var selectedSource: BookSource? {
        if let matched = exploreSources.first(where: { $0.bookSourceUrl == selectedSourceURL }) {
            return matched
        }
        return exploreSources.first
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let source = selectedSource {
                    SourceDiscoverContentView(
                        source: source,
                        hasMultipleSources: !exploreSources.isEmpty,
                        showsSourcePicker: $showsSourcePicker,
                        showsFilterSheet: $showsFilterSheet,
                        showsLogin: $showsLogin,
                        onOpenPage: { address in
                            browserEntry = BrowserEntryPresentation(entry: .open(address))
                        }
                    )
                    .id(source.id)
                } else {
                    emptySourcesState
                }
            }
            .background(PageBackgroundView(scope: .explore, base: DSColor.background).ignoresSafeArea())
            .pageBackgroundToolbar(for: .explore)
            .rootTabTitle(localized("發現"), onScroll: .minimizesBar)
            .toolbar {
                if let onDismiss {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(DSFont.toolbarIcon)
                        }
                        .accessibilityLabel(localized("關閉"))
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            showsGlobalSearch = true
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(DSFont.toolbarIcon)
                        }
                        .accessibilityLabel(localized("搜索"))

                        if let source = selectedSource,
                           !source.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                showsLogin = true
                            } label: {
                                Image(systemName: "person.crop.circle")
                                    .font(DSFont.toolbarIcon)
                            }
                            .accessibilityLabel(localized("登入"))
                        }

                        Button {
                            NotificationCenter.default.post(name: .sourceDiscoverRefreshRequested, object: nil)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(DSFont.toolbarIcon)
                        }
                        .disabled(selectedSource == nil)
                        .accessibilityLabel(localized("重新整理"))
                    }
                }
            }
            .exploreRouteDestinations(openBrowser: { entry in
                browserEntry = BrowserEntryPresentation(entry: entry)
            })
            .navigationDestination(isPresented: $showsGlobalSearch) {
                SearchView()
            }
        }
        .sheet(isPresented: $showsSourcePicker) {
            DiscoverSourcePickerSheet(
                sources: exploreSources,
                selectedSourceURL: selectedSource?.bookSourceUrl ?? ""
            ) { picked in
                selectedSourceURL = picked.bookSourceUrl
                UserDefaults.standard.set(picked.bookSourceUrl, forKey: Self.lastSourceURLKey)
                showsSourcePicker = false
            }
        }
        .fullScreenCover(item: $browserEntry) { presentation in
            NavigationStack {
                BrowserPage(browser: browser, entry: presentation.entry)
            }
            .environmentObject(store)
        }
        .onAppear {
            refreshAvailableSources()
        }
        .onReceive(sourceStore.sourcesPublisher.receive(on: DispatchQueue.main)) { sources in
            exploreSources = DiscoverViewModel.exploreSources(in: sources)
            syncSelectedSourceIfNeeded()
        }
    }

    private func refreshAvailableSources() {
        exploreSources = DiscoverViewModel.exploreSources(in: sourceStore)
        syncSelectedSourceIfNeeded()
    }

    private func syncSelectedSourceIfNeeded() {
        if selectedSourceURL.isEmpty || !exploreSources.contains(where: { $0.bookSourceUrl == selectedSourceURL }) {
            if let first = exploreSources.first {
                selectedSourceURL = first.bookSourceUrl
                UserDefaults.standard.set(first.bookSourceUrl, forKey: Self.lastSourceURLKey)
            }
        }
    }

    private var emptySourcesState: some View {
        ContentUnavailableView {
            Label(localized("暫無支援發現的書源"), systemImage: "safari")
        } description: {
            Text(localized("請先在「設定 → 來源配置管理」匯入並啟用支援發現的書源。"))
        }
    }
}

private extension Notification.Name {
    static let sourceDiscoverRefreshRequested = Notification.Name("SourceDiscoverRefreshRequested")
}

// MARK: - Single Source Discover Content (On-Demand Single Category)

private struct SourceDiscoverContentView: View {
    let source: BookSource
    let hasMultipleSources: Bool
    @Binding var showsSourcePicker: Bool
    @Binding var showsFilterSheet: Bool
    @Binding var showsLogin: Bool
    let onOpenPage: (String) -> Void

    @StateObject private var discover: DiscoverViewModel
    @State private var selectedGroupID: String?
    @State private var selectedCategoryKey: String?
    @State private var books: [DiscoverBookDisplay] = []
    @State private var currentPage: Int = 1
    @State private var hasMore: Bool = false
    @State private var isLoadingBooks: Bool = false
    @State private var booksError: String?
    @State private var loadTask: Task<Void, Never>?

    init(
        source: BookSource,
        hasMultipleSources: Bool,
        showsSourcePicker: Binding<Bool>,
        showsFilterSheet: Binding<Bool>,
        showsLogin: Binding<Bool>,
        onOpenPage: @escaping (String) -> Void
    ) {
        self.source = source
        self.hasMultipleSources = hasMultipleSources
        _showsSourcePicker = showsSourcePicker
        _showsFilterSheet = showsFilterSheet
        _showsLogin = showsLogin
        self.onOpenPage = onOpenPage
        _discover = StateObject(wrappedValue: DiscoverViewModel(source: source))
    }

    private var groups: [DiscoverCategoryGroup] {
        discover.categoryGroups
    }

    private var activeGroup: DiscoverCategoryGroup? {
        if let selectedGroupID, let matched = groups.first(where: { $0.id == selectedGroupID }) {
            return matched
        }
        return groups.first
    }

    private var activeCategories: [DiscoverCardItem] {
        activeGroup?.items ?? []
    }

    private var selectedCategory: DiscoverCardItem? {
        if let selectedCategoryKey,
           let matched = activeCategories.first(where: { $0.stableKey == selectedCategoryKey }) {
            return matched
        }
        return activeCategories.first(where: { !$0.isAction }) ?? activeCategories.first
    }

    var body: some View {
        booksContentArea
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    categoryControlBar
                    Divider().opacity(0.4)
                }
                .background(.ultraThinMaterial)
            }
        .onAppear {
            if discover.rawItems.isEmpty && !discover.isLoadingItems {
                discover.reload()
            }
        }
        .onChange(of: discover.rawItems.count) { _, _ in
            ensureValidSelectionAndLoad()
        }
        .onChange(of: discover.sections.count) { _, _ in
            ensureValidSelectionAndLoad()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sourceDiscoverRefreshRequested)) { _ in
            refreshCurrentCategory(forceReloadCategories: true)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .bookSourceLoginInfoDidChange)
                .receive(on: DispatchQueue.main)
        ) { note in
            guard note.userInfo?["sourceURL"] as? String == source.bookSourceUrl else { return }
            refreshCurrentCategory(forceReloadCategories: true)
        }
        .sheet(isPresented: $showsFilterSheet) {
            DiscoverFiltersAndCategoriesSheet(
                discover: discover,
                groups: groups,
                selectedCategoryKey: selectedCategory?.stableKey,
                onSelectCategory: { groupID, item in
                    selectedGroupID = groupID
                    handleCategoryTap(item)
                    showsFilterSheet = false
                }
            )
        }
        .sheet(isPresented: $showsLogin) {
            BookSourceLoginSheet(source: source) {
                showsLogin = false
            }
        }
    }

    // MARK: - Category Control Bar

    @ViewBuilder
    private var categoryControlBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 0)
                Button {
                    showsSourcePicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DSColor.accent)
                        Text(source.bookSourceName)
                            .font(DSFont.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color(uiColor: .tertiarySystemFill))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasMultipleSources)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            if groups.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(groups) { group in
                            let isSelected = group.id == activeGroup?.id
                            Button {
                                selectedGroupID = group.id
                                if let firstFetchable = group.items.first(where: { !$0.isAction }) ?? group.items.first {
                                    handleCategoryTap(firstFetchable)
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    Text(group.title)
                                        .font(isSelected ? DSFont.subheadline.weight(.semibold) : DSFont.subheadline)
                                        .foregroundStyle(isSelected ? DSColor.accent : DSColor.textSecondary)
                                    Rectangle()
                                        .fill(isSelected ? DSColor.accent : Color.clear)
                                        .frame(height: 2)
                                        .clipShape(Capsule())
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                }
            }

            HStack(spacing: 8) {
                if discover.isLoadingItems && activeCategories.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(localized("載入分類中…"))
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(activeCategories) { item in
                                let isSelected = item.stableKey == selectedCategory?.stableKey && !item.isAction
                                Button {
                                    handleCategoryTap(item)
                                } label: {
                                    HStack(spacing: 4) {
                                        if item.isAction {
                                            Image(systemName: "safari")
                                                .font(.system(size: 11))
                                        }
                                        Text(item.title)
                                            .font(DSFont.subheadline.weight(isSelected ? .semibold : .regular))
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? DSColor.accentLight : DSColor.surface)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? DSColor.accent.opacity(0.45) : DSColor.separator.opacity(0.45),
                                                lineWidth: 0.75
                                            )
                                    )
                                    .foregroundStyle(isSelected ? DSColor.accent : DSColor.textPrimary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.leading, DSSpacing.lg)
                        .padding(.trailing, 4)
                        .padding(.vertical, 8)
                    }
                }

                Spacer(minLength: 0)

                if !groups.isEmpty || !discover.filters.isEmpty {
                    Button {
                        showsFilterSheet = true
                    } label: {
                        Image(systemName: discover.filters.isEmpty ? "square.grid.2x2" : "line.3.horizontal.decrease.circle")
                            .font(.system(size: 17))
                            .foregroundStyle(DSColor.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localized("全部分類與篩選"))
                }
            }
        }
        .background(Color.clear)
    }

    // MARK: - Books List (White Rounded Cards)

    @ViewBuilder
    private var booksContentArea: some View {
        if let exploreError = discover.exploreError {
            ContentUnavailableView {
                Label(localized("載入分類失敗"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(exploreError)
            } actions: {
                Button(localized("重試")) {
                    discover.reload(forceRefresh: true)
                }
                .buttonStyle(.borderedProminent)
            }
        } else if isLoadingBooks && books.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                Text(localized("載入書單中…"))
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let booksError, books.isEmpty {
            ContentUnavailableView {
                Label(localized("載入失敗"), systemImage: "wifi.exclamationmark")
            } description: {
                Text(booksError)
            } actions: {
                Button(localized("重試")) {
                    if let category = selectedCategory {
                        loadFirstPage(for: category)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if books.isEmpty && !discover.isLoadingItems {
            ContentUnavailableView {
                Label(localized("暫無書籍"), systemImage: "books.vertical")
            } description: {
                Text(localized("目前分類暫時沒有內容，可以切換其他分類或下拉重新整理。"))
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(books.enumerated()), id: \.element.id) { index, display in
                        NavigationLink(value: ExploreNavigationRoute.book(display.book)) {
                            DiscoverBookCard(
                                display: display,
                                sourceName: source.bookSourceName
                            )
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if index >= books.count - 4 {
                                loadNextPageIfNeeded()
                            }
                        }
                    }

                    if isLoadingBooks && !books.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    } else if let booksError, !books.isEmpty {
                        Button {
                            loadNextPageIfNeeded()
                        } label: {
                            Label(localized("載入更多失敗，點按重試（\(booksError)）"), systemImage: "arrow.clockwise")
                                .font(DSFont.caption)
                                .foregroundStyle(DSColor.accent)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    } else if !hasMore && !books.isEmpty {
                        Text(localized("已顯示全部結果"))
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textTertiary)
                            .padding(.vertical, 14)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .softScrollEdges()
            .refreshable {
                refreshCurrentCategory(forceReloadCategories: false)
            }
        }
    }

    // MARK: - Selection & On-Demand Paging

    private func ensureValidSelectionAndLoad() {
        guard !groups.isEmpty else { return }
        if selectedGroupID == nil || !groups.contains(where: { $0.id == selectedGroupID }) {
            selectedGroupID = groups.first?.id
        }
        if let currentKey = selectedCategoryKey,
           let matched = activeCategories.first(where: { $0.stableKey == currentKey }) {
            if books.isEmpty && !isLoadingBooks && booksError == nil {
                loadFirstPage(for: matched)
            }
        } else if let first = activeCategories.first(where: { !$0.isAction }) {
            selectedCategoryKey = first.stableKey
            loadFirstPage(for: first)
        }
    }

    private func handleCategoryTap(_ item: DiscoverCardItem) {
        if item.isAction, let actionURL = item.actionURL {
            onOpenPage(actionURL)
            return
        }
        selectedCategoryKey = item.stableKey
        loadFirstPage(for: item)
    }

    private func refreshCurrentCategory(forceReloadCategories: Bool) {
        if forceReloadCategories {
            books = []
            selectedCategoryKey = nil
            discover.reload(forceRefresh: true)
        } else if let category = selectedCategory {
            loadFirstPage(for: category)
        }
    }

    private func loadFirstPage(for item: DiscoverCardItem) {
        loadTask?.cancel()
        books = []
        booksError = nil
        currentPage = 1
        hasMore = false
        isLoadingBooks = true

        let section = DiscoverShowcaseSection(
            item: item,
            coverBaseURL: source.bookSourceUrl,
            coverHeaders: source.parsedHeaders
        )
        loadTask = Task { @MainActor in
            do {
                let loaded = try await SectionPageLoader.live.books(
                    page: 1,
                    of: section,
                    in: source,
                    after: []
                )
                guard !Task.isCancelled else { return }
                books = loaded
                currentPage = 2
                hasMore = !loaded.isEmpty
                isLoadingBooks = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                booksError = error.localizedDescription
                isLoadingBooks = false
            }
        }
    }

    private func loadNextPageIfNeeded() {
        guard hasMore, !isLoadingBooks, let item = selectedCategory, !item.isAction else { return }
        isLoadingBooks = true
        booksError = nil
        let pageToFetch = currentPage
        let existing = books.map(\.book)
        let section = DiscoverShowcaseSection(
            item: item,
            coverBaseURL: source.bookSourceUrl,
            coverHeaders: source.parsedHeaders
        )

        loadTask = Task { @MainActor in
            do {
                let additional = try await SectionPageLoader.live.books(
                    page: pageToFetch,
                    of: section,
                    in: source,
                    after: existing
                )
                guard !Task.isCancelled else { return }
                books.append(contentsOf: additional)
                currentPage = pageToFetch + 1
                hasMore = !additional.isEmpty
                isLoadingBooks = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                booksError = error.localizedDescription
                isLoadingBooks = false
            }
        }
    }
}

// MARK: - Refined Book Card

private struct DiscoverBookCard: View {
    let display: DiscoverBookDisplay
    let sourceName: String

    private var book: OnlineBook { display.book }

    private var tags: [String] {
        var result: [String] = []
        let words = book.wordCount.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { result.append(words) }
        let kinds = book.kind
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        result.append(contentsOf: kinds.prefix(2))
        return result
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            BookCoverImage(onlineBook: book)
                .frame(width: 52, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: BookshelfCoverStyle.cornerRadius)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 3)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(DSFont.fixed(size: 16, weight: .semibold))
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !book.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Label(book.author, systemImage: "person")
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                            .lineLimit(1)
                    }
                    Text("·")
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textTertiary)
                    Text(sourceName)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textTertiary)
                        .lineLimit(1)
                }

                let latest = book.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
                if !latest.isEmpty {
                    Text(String(format: localized("最新：%@"), latest))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(1)
                } else if !display.intro.isEmpty {
                    Text(display.intro)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(2)
                }

                if !tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DSColor.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(DSColor.background)
                                )
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

// MARK: - Source Picker Sheet

private struct DiscoverSourcePickerSheet: View {
    let sources: [BookSource]
    let selectedSourceURL: String
    let onSelect: (BookSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var sortAlphabetically = false
    @State private var selectedGroup: String? = nil

    private var allGroups: [String] {
        let names = Set(sources.flatMap { DiscoverViewModel.groupNames(of: $0) })
        return names.sorted()
    }

    private var filteredSources: [BookSource] {
        let base = DiscoverViewModel.exploreSources(sources, inGroup: selectedGroup, matching: query)
        if sortAlphabetically {
            return base.sorted { $0.bookSourceName.localizedStandardCompare($1.bookSourceName) == .orderedAscending }
        }
        return base
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredSources.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(filteredSources) { source in
                        Button {
                            onSelect(source)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.bookSourceName)
                                        .font(DSFont.body)
                                        .foregroundStyle(DSColor.textPrimary)
                                    if !source.bookSourceGroup.isEmpty {
                                        Text(source.bookSourceGroup)
                                            .font(DSFont.caption)
                                            .foregroundStyle(DSColor.textSecondary)
                                    }
                                }
                                Spacer()
                                if source.bookSourceUrl == selectedSourceURL {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DSColor.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: localized("搜尋書源"))
            .navigationTitle(localized("選擇書源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(localized("關閉")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            sortAlphabetically.toggle()
                        } label: {
                            Image(systemName: "textformat.abc")
                                .foregroundStyle(sortAlphabetically ? DSColor.accent : DSColor.textSecondary)
                        }
                        .accessibilityLabel(localized("按名稱排序"))

                        if !allGroups.isEmpty {
                            Menu {
                                Button {
                                    selectedGroup = nil
                                } label: {
                                    if selectedGroup == nil {
                                        Label(localized("全部分組"), systemImage: "checkmark")
                                    } else {
                                        Text(localized("全部分組"))
                                    }
                                }
                                ForEach(allGroups, id: \.self) { group in
                                    Button {
                                        selectedGroup = group
                                    } label: {
                                        if selectedGroup == group {
                                            Label(group, systemImage: "checkmark")
                                        } else {
                                            Text(group)
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "line.3.horizontal.decrease.circle")
                                    .foregroundStyle(selectedGroup != nil ? DSColor.accent : DSColor.textSecondary)
                            }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Filters & All Categories Sheet

private struct DiscoverFiltersAndCategoriesSheet: View {
    @ObservedObject var discover: DiscoverViewModel
    let groups: [DiscoverCategoryGroup]
    let selectedCategoryKey: String?
    let onSelectCategory: (String, DiscoverCardItem) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !discover.filters.isEmpty {
                    Section(localized("書源篩選")) {
                        ForEach(discover.filters) { filter in
                            Picker(filter.title, selection: Binding(
                                get: { filter.selected },
                                set: { newValue in
                                    _ = discover.selectFilter(filter, value: newValue)
                                }
                            )) {
                                ForEach(filter.options, id: \.self) { option in
                                    Text(option).tag(option)
                                }
                            }
                        }
                    }
                }

                ForEach(groups) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            Button {
                                onSelectCategory(group.id, item)
                            } label: {
                                HStack {
                                    Text(item.title)
                                        .foregroundStyle(DSColor.textPrimary)
                                    Spacer()
                                    if item.stableKey == selectedCategoryKey {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(DSColor.accent)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(localized("分類與篩選"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(localized("完成")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
