import SwiftUI
import UIKit

/// Full per-rule book source debugger.
/// Styled consistently with `BookSourceEditView` (segmented tabs, full-screen presentation)
/// and organized into 4 result tabs: 解析結果 / 解析過程 / 請求與響應 / 規則定義.
struct BookSourceRuleDebugView: View {

    @State private var currentSource: BookSource
    @StateObject private var engine: BookSourceDebugEngine

    @State private var selectedTab: DebugTab = .search
    @State private var resultTab: ResultSubTab = .result
    @State private var selectedBookIndex: Int = 0
    @State private var showAllBooks: Bool = false

    @State private var keyword: String = ""
    @State private var exploreURL: String = ""
    @State private var selectedExploreTitle: String = ""
    @State private var detailURL: String = ""
    @State private var tocURL: String = ""
    @State private var contentURL: String = ""
    @State private var page: Int = 1

    @State private var showCopiedAlert = false
    @State private var copiedMessage = localized("已複製到剪貼簿。")
    @State private var showEditSheet = false
    @State private var showVariablesSheet = false
    @State private var showLoginSheet = false
    @State private var fullTextSheet: FullTextDetail? = nil
    @State private var recentKeywords: [String] = []
    @FocusState private var focusedRuleField: String?

    @Environment(\.dismiss) private var dismiss

    private static let recentKeywordsKey = "yd_source_debug_recent_keywords"
    private static let hotKeywords = ["至尊", "系统", "校园", "我的"]

    enum DebugTab: String, CaseIterable, Identifiable {
        case search       = "搜索"
        case explore      = "發現"
        case detail       = "詳情"
        case toc          = "目錄"
        case content      = "正文"
        case fullPipeline = "全流程"
        var id: String { rawValue }

        var stageKey: DebugStageKey {
            switch self {
            case .search: return .search
            case .explore: return .explore
            case .detail: return .detail
            case .toc: return .toc
            case .content: return .content
            case .fullPipeline: return .fullPipeline
            }
        }
    }

    enum ResultSubTab: String, CaseIterable, Identifiable {
        case result   = "解析結果"
        case process  = "解析過程"
        case network  = "請求與響應"
        case ruleDef  = "規則定義"
        var id: String { rawValue }
    }

    struct FullTextDetail: Identifiable {
        let id = UUID()
        let title: String
        let text: String
        var isSourceCode: Bool = false
    }

    init(source: BookSource, initialTab: DebugTab = .search, initialURL: String = "") {
        _currentSource = State(initialValue: source)
        _engine = StateObject(wrappedValue: BookSourceDebugEngine(source: source))
        _selectedTab = State(initialValue: initialTab)
        switch initialTab {
        case .explore: _exploreURL = State(initialValue: initialURL)
        case .detail:  _detailURL = State(initialValue: initialURL)
        case .toc:     _tocURL = State(initialValue: initialURL)
        case .content: _contentURL = State(initialValue: initialURL)
        case .search, .fullPipeline:
            _keyword = State(initialValue: source.ruleSearch.checkKeyWord)
        }
    }

    private var activeSnapshot: DebugStageSnapshot {
        engine.snapshot(for: selectedTab.stageKey)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stageSegmentedBar
                inputArea
                Divider()
                resultSubTabBar
                Divider()
                subTabContent
            }
            .background(DSColor.background)
            .navigationTitle(currentSource.bookSourceName.isEmpty ? localized("書源調試") : currentSource.bookSourceName)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(localized("關閉"))
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !currentSource.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !currentSource.loginUi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            showLoginSheet = true
                        } label: {
                            Image(systemName: "person.crop.circle")
                        }
                        .accessibilityLabel(localized("登入"))
                    }
                    Menu {
                        Button {
                            showEditSheet = true
                        } label: {
                            Label(localized("完整編輯來源配置"), systemImage: "square.and.pencil")
                        }
                        Button {
                            showVariablesSheet = true
                        } label: {
                            Label(localized("查看／設置源變量"), systemImage: "slider.horizontal.3")
                        }
                        Divider()
                        Button {
                            UIPasteboard.general.string = DebugLogEntry.plainText(of: activeSnapshot.logs)
                            copiedMessage = localized("除錯紀錄已複製到剪貼簿。")
                            showCopiedAlert = true
                        } label: {
                            Label(localized("複製當前日誌"), systemImage: "doc.on.doc")
                        }
                        .disabled(activeSnapshot.logs.isEmpty)
                        Button(role: .destructive) {
                            engine.clear(stage: selectedTab.stageKey)
                        } label: {
                            Label(localized("清空當前紀錄"), systemImage: "trash")
                        }
                        .disabled(activeSnapshot.logs.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel(localized("更多操作"))
                }
            }
            .onAppear {
                engine.selectStage(selectedTab.stageKey)
                recentKeywords = UserDefaults.standard.stringArray(forKey: Self.recentKeywordsKey) ?? []
                if selectedTab == .explore {
                    Task { await engine.loadExploreCategoriesIfNeeded() }
                }
            }
            .onChange(of: selectedTab) { _, newTab in
                engine.selectStage(newTab.stageKey)
                selectedBookIndex = 0
                showAllBooks = false
                if newTab == .explore {
                    Task { await engine.loadExploreCategoriesIfNeeded() }
                }
            }
            .alert(localized("已複製"), isPresented: $showCopiedAlert) {
                Button(localized("好"), role: .cancel) {}
            } message: {
                Text(copiedMessage)
            }
            .fullScreenCover(isPresented: $showEditSheet) {
                BookSourceEditView(source: currentSource) { updated in
                    currentSource = updated
                    BookSourceStore.shared.update(updated)
                    engine.updateSource(updated)
                }
            }
            .sheet(isPresented: $showLoginSheet) {
                BookSourceFormLoginView(source: currentSource, onDismiss: { showLoginSheet = false })
            }
            .sheet(isPresented: $showVariablesSheet) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readablePanelWidth) {
                    RuntimeVariableEditorView(
                        title: localized("設置源變量"),
                        comment: SourceVariableEditing.comment(source: currentSource),
                        initialValue: SourceVariableEditing.currentValue(for: currentSource)
                    ) { newValue in
                        SourceVariableEditing.save(newValue, for: currentSource)
                        return nil
                    }
                }
            }
            .fullScreenCover(item: $fullTextSheet) { item in
                DebugFullTextSheetView(
                    title: item.title,
                    rawText: item.text,
                    isSourceCode: item.isSourceCode,
                    onCopy: { message in
                        copiedMessage = message
                        showCopiedAlert = true
                    },
                    onDismiss: {
                        fullTextSheet = nil
                    }
                )
            }
        }
    }

    // MARK: - Top Stage Segmented Bar

    private var stageSegmentedBar: some View {
        Picker(localized("解析階段"), selection: $selectedTab) {
            ForEach(DebugTab.allCases) { tab in
                Text(localized(tab.rawValue)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DSColor.background)
    }

    private var resultSubTabBar: some View {
        Picker(localized("調試視圖"), selection: $resultTab) {
            ForEach(ResultSubTab.allCases) { sub in
                Text(localized(sub.rawValue)).tag(sub)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemBackground))
    }

    // MARK: - Input Area

    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if selectedTab == .search || selectedTab == .fullPipeline {
                HStack(spacing: 8) {
                    TextField(
                        selectedTab == .fullPipeline
                            ? localized("全流程關鍵字（搜索→詳情→目錄→正文）")
                            : localized("搜索關鍵字"),
                        text: $keyword
                    )
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit { Task { await runCurrentTab() } }

                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if selectedTab == .search {
                        Stepper("P\(page)", value: $page, in: 1...999)
                            .fixedSize()
                            .accessibilityStepper(localized("頁碼"), value: $page, in: 1...999, valueText: "\(page)")
                    }

                    runButton
                }

                keywordChipsRow
            } else if selectedTab == .explore {
                exploreInputView
            } else {
                HStack(spacing: 8) {
                    TextField(localized("輸入目標 URL"), text: activeURLBinding)
                        .textFieldStyle(.roundedBorder)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { Task { await runCurrentTab() } }

                    Button(localized("貼上")) {
                        if let pasted = UIPasteboard.general.string {
                            activeURLBinding.wrappedValue = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    .font(DSFont.caption)
                    .buttonStyle(.bordered)

                    if !activeURLBinding.wrappedValue.isEmpty {
                        Button {
                            activeURLBinding.wrappedValue = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(DSColor.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    runButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(DSColor.background)
    }

    private var runButton: some View {
        Button {
            Task { await runCurrentTab() }
        } label: {
            if engine.isRunning {
                ProgressView().tint(DSColor.textOnAccent)
                    .padding(.horizontal, 10)
            } else {
                Text(localized("執行"))
                    .font(DSFont.subheadline.weight(.semibold))
                    .padding(.horizontal, 8)
            }
        }
        .buttonStyle(.onAccentProminent(working: engine.isRunning, title: Text(localized("執行"))))
    }

    private var keywordChipsRow: some View {
        let merged = Array(NSOrderedSet(array: Self.hotKeywords + recentKeywords)).compactMap { $0 as? String }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(merged.prefix(8), id: \.self) { item in
                    Button {
                        keyword = item
                    } label: {
                        Text(item)
                            .font(DSFont.caption)
                            .foregroundStyle(keyword == item ? DSColor.accent : DSColor.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color(uiColor: .tertiarySystemFill))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var exploreInputView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField(localized("發現規則 URL"), text: $exploreURL)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)

                Stepper("P\(page)", value: $page, in: 1...999)
                    .fixedSize()

                runButton
            }

            if engine.isLoadingExploreCategories {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.75)
                    Text(localized("正在載入發現分類…"))
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
            } else if !engine.exploreCategories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(engine.exploreCategories.prefix(20).enumerated()), id: \.offset) { _, item in
                            let title = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let url = (item.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let isSelected = exploreURL == url
                            Button {
                                exploreURL = url
                                selectedExploreTitle = title
                                Task { await engine.runExplore(ruleUrl: url, title: title, page: page) }
                            } label: {
                                Text(title.isEmpty ? url : title)
                                    .font(DSFont.caption)
                                    .foregroundStyle(isSelected ? AnyShapeStyle(DSColor.textOnAccent) : AnyShapeStyle(DSColor.textPrimary))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(isSelected ? DSColor.accent : Color(uiColor: .tertiarySystemFill))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if let err = engine.exploreCategoriesError {
                Text(localized("發現分類載入失敗：") + err)
                    .font(DSFont.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var activeURLBinding: Binding<String> {
        switch selectedTab {
        case .detail:  return $detailURL
        case .toc:     return $tocURL
        case .content: return $contentURL
        default:       return $detailURL
        }
    }

    // MARK: - 4 Result Sub-Tabs Content

    @ViewBuilder
    private var subTabContent: some View {
        Group {
            switch resultTab {
            case .result:
                resultTabView
            case .process:
                processTabView
            case .network:
                networkTabView
            case .ruleDef:
                ruleDefinitionEditView
            }
        }
        .background(OutsideTapSelectionDismisser())
        .onChange(of: selectedTab) { _, _ in
            DebugTextSelectionHelper.clearActiveSelection()
        }
        .onChange(of: resultTab) { _, _ in
            DebugTextSelectionHelper.clearActiveSelection()
        }
    }

    // MARK: Tab 1: 解析結果

    @ViewBuilder
    private var resultTabView: some View {
        let snap = activeSnapshot
        let hasContent = !(snap.contentText ?? "").isEmpty
        if selectedTab == .content,
           let media = resolvedMediaNotice(for: snap.contentText),
           (!snap.badges.isEmpty || hasContent) {
            nonTextMediaNoticeCard(media: media, badges: snap.badges, content: snap.contentText)
        } else if snap.books.isEmpty && snap.bookInfo == nil && snap.chapters.isEmpty && !hasContent {
            if let err = snap.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.red)
                    Text(err)
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedTab == .fullPipeline,
                      !snap.badges.isEmpty,
                      let media = resolvedMediaNotice(for: snap.contentText) {
                nonTextMediaNoticeCard(media: media, badges: snap.badges, content: snap.contentText)
            } else {
                emptyPlaceholder(icon: "doc.text.magnifyingglass", text: localized("點擊「執行」查看解析結果"))
            }
        } else {
            List {
                if !snap.badges.isEmpty {
                    Section {
                        stageBadgesRow(snap.badges)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                }

                if !snap.books.isEmpty {
                    let safeIndex = min(selectedBookIndex, snap.books.count - 1)
                    let selectedBook = snap.books[safeIndex]
                    Section {
                        selectedBookDetailCard(selectedBook, index: safeIndex)
                    } header: {
                        Text(localized("詳細解析結果"))
                    }

                    let visibleBooks = showAllBooks ? snap.books : Array(snap.books.prefix(3))
                    Section {
                        ForEach(Array(visibleBooks.enumerated()), id: \.element.id) { idx, book in
                            selectableBookRow(book, index: idx, isSelected: idx == safeIndex)
                        }
                        if snap.books.count > 3 && !showAllBooks {
                            Button {
                                showAllBooks = true
                            } label: {
                                HStack {
                                    Spacer()
                                    Text(localized("顯示更多（共 \(snap.books.count) 本）"))
                                        .font(DSFont.subheadline.weight(.medium))
                                        .foregroundStyle(DSColor.accent)
                                    Spacer()
                                }
                            }
                        }
                    } header: {
                        Text(localized("書籍列表"))
                    }
                }

                if let info = snap.bookInfo {
                    Section(header: Text(localized("書籍詳情"))) {
                        detailPreviewRow(info)
                    }
                }

                if !snap.chapters.isEmpty {
                    Section(header: Text(localized("章節目錄"))) {
                        ForEach(snap.chapters.prefix(10)) { ch in
                            chapterResultRow(ch)
                        }
                    }
                }

                if let content = snap.contentText, !content.isEmpty {
                    Section(header: Text(contentSectionHeader(content))) {
                        if let media = resolvedMediaNotice(for: content) {
                            nonTextMediaInnerCard(media: media, content: content)
                                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                                .listRowSeparator(.hidden)
                        } else {
                            contentPreviewRow(content)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func selectedBookDetailCard(_ book: OnlineBook, index: Int) -> some View {
        let fields = configuredBookFields(for: book)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(localized("第 \(index + 1) 本：\(book.name.isEmpty ? "（未解析出書名）" : book.name)"))
                    .font(DSFont.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button(localized("測詳情")) {
                    detailURL = book.bookUrl
                    selectedTab = .detail
                    Task { await engine.runBookInfo(url: book.bookUrl, runtimeVariables: book.runtimeVariables) }
                }
                .font(DSFont.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .disabled(book.bookUrl.isEmpty)
            }

            SelectableKeyValueTextView(fields: fields)
        }
        .padding(.vertical, 4)
    }

    private func configuredBookFields(for book: OnlineBook) -> [(String, String)] {
        var rows: [(String, String)] = []
        let isExplore = (selectedTab == .explore)
        let nameRule = isExplore ? currentSource.ruleExplore.name : currentSource.ruleSearch.name
        let authorRule = isExplore ? currentSource.ruleExplore.author : currentSource.ruleSearch.author
        let kindRule = isExplore ? currentSource.ruleExplore.kind : currentSource.ruleSearch.kind
        let wordRule = isExplore ? currentSource.ruleExplore.wordCount : currentSource.ruleSearch.wordCount
        let lastRule = isExplore ? currentSource.ruleExplore.lastChapter : currentSource.ruleSearch.lastChapter
        let coverRule = isExplore ? currentSource.ruleExplore.coverUrl : currentSource.ruleSearch.coverUrl
        let introRule = isExplore ? currentSource.ruleExplore.intro : currentSource.ruleSearch.intro
        let urlRule = isExplore ? currentSource.ruleExplore.bookUrl : currentSource.ruleSearch.bookUrl

        if !nameRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.name.isEmpty {
            rows.append((localized("書名"), book.name))
        }
        if !authorRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.author.isEmpty {
            rows.append((localized("作者"), book.author))
        }
        if !kindRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.kind.isEmpty {
            rows.append((localized("分類"), book.kind))
        }
        if !wordRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.wordCount.isEmpty {
            rows.append((localized("字數"), book.wordCount))
        }
        if !lastRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.lastChapter.isEmpty {
            rows.append((localized("最新章"), book.lastChapter))
        }
        if !coverRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.coverUrl.isEmpty {
            rows.append((localized("封面"), book.coverUrl))
        }
        if !introRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.intro.isEmpty {
            rows.append((localized("簡介"), book.intro))
        }
        if !urlRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !book.bookUrl.isEmpty {
            rows.append((localized("詳情URL"), book.bookUrl))
        }
        return rows
    }

    private func selectableBookRow(_ book: OnlineBook, index: Int, isSelected: Bool) -> some View {
        Button {
            selectedBookIndex = index
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? DSColor.accent : DSColor.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name.isEmpty ? localized("（無書名）") : book.name)
                        .font(DSFont.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.textPrimary)
                    Text(book.author.isEmpty ? localized("未知作者") : book.author)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                    if !book.bookUrl.isEmpty {
                        Text(book.bookUrl)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(DSColor.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
    }

    // MARK: Tab 2: 解析過程 (通篇文本、仅当前选中书籍、每条规则之间留空一行、无分割线)

    @ViewBuilder
    private var processTabView: some View {
        let snap = activeSnapshot
        let steps = snap.processSteps(forItemIndex: selectedBookIndex)
        if steps.isEmpty && snap.logs.isEmpty {
            emptyPlaceholder(icon: "list.bullet.rectangle", text: localized("點擊「執行」查看解析過程"))
        } else {
            let fullProcessText = buildProcessPlainText(snap: snap, steps: steps)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    if let duration = snap.totalDurationSeconds {
                        Text(String(format: localized("⎣ 總共解析時長：%.5f 秒"), duration))
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(DSColor.accent)
                    }
                    Spacer()
                    Button(localized("複製全部")) {
                        UIPasteboard.general.string = fullProcessText
                        copiedMessage = localized("解析過程已複製到剪貼簿。")
                        showCopiedAlert = true
                    }
                    .font(DSFont.caption.weight(.medium))
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider()

                SelectableProcessTextView(text: fullProcessText)
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private func buildProcessPlainText(snap: DebugStageSnapshot, steps: [DebugProcessStep]) -> String {
        if steps.isEmpty {
            return snap.logs.map(\.plainText).joined(separator: "\n\n")
        }
        return steps.map(\.formattedText).joined(separator: "\n\n")
    }

    // MARK: Tab 3: 請求與響應

    @ViewBuilder
    private var networkTabView: some View {
        let traces = activeSnapshot.networkTraces
        if traces.isEmpty {
            emptyPlaceholder(icon: "network", text: localized("點擊「執行」查看請求與響應詳情"))
        } else {
            List {
                ForEach(Array(traces.enumerated()), id: \.element.id) { idx, trace in
                    Section(header: Text(networkSectionTitle(trace: trace, index: idx, traces: traces))) {
                        let summaryText = buildNetworkSummaryText(trace: trace)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(localized("請求與響應摘要"))
                                    .font(DSFont.caption.weight(.medium))
                                    .foregroundStyle(DSColor.textSecondary)
                                Spacer()
                                Button(localized("複製")) {
                                    UIPasteboard.general.string = summaryText
                                    copiedMessage = localized("請求與響應資訊已複製到剪貼簿。")
                                    showCopiedAlert = true
                                }
                                .font(DSFont.caption)
                                .buttonStyle(.bordered)
                            }

                            SelectableProcessTextView(
                                text: summaryText,
                                isScrollEnabled: false,
                                contentInset: UIEdgeInsets(top: 2, left: 0, bottom: 4, right: 0)
                            )
                        }
                        .padding(.vertical, 4)

                        Button {
                            fullTextSheet = FullTextDetail(
                                title: localized("原始響應"),
                                text: trace.responseBody,
                                isSourceCode: true
                            )
                        } label: {
                            HStack {
                                Label(localized("原始響應"), systemImage: "curlybraces")
                                    .font(DSFont.subheadline.weight(.medium))
                                    .foregroundStyle(trace.responseBody.isEmpty ? DSColor.textSecondary : DSColor.accent)
                                Spacer()
                                Text(trace.responseBody.isEmpty ? localized("（無）") : "\(trace.responseBody.count) 字符")
                                    .font(DSFont.caption)
                                    .foregroundStyle(DSColor.textSecondary)
                                if !trace.responseBody.isEmpty {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.textSecondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .disabled(trace.responseBody.isEmpty)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func networkSectionTitle(trace: DebugNetworkTrace, index: Int, traces: [DebugNetworkTrace]) -> String {
        let base = trace.stageLabel.isEmpty ? localized("網絡請求") : localized(trace.stageLabel)
        let sameLabelCount = traces.filter { $0.stageLabel == trace.stageLabel }.count
        if sameLabelCount <= 1 {
            return base
        }
        let rank = traces[0...index].filter { $0.stageLabel == trace.stageLabel }.count
        return "\(base) #\(rank)"
    }

    private func buildNetworkSummaryText(trace: DebugNetworkTrace) -> String {
        let isWebView = trace.method.hasPrefix("WebView")
        let codeText = trace.statusCode.map { "\($0)" } ?? (isWebView ? "WebView" : localized("未知"))
        let reqHeaders = trace.requestHeaders.isEmpty ? localized("（無）") : formatHeaders(trace.requestHeaders)
        let reqBody = trace.requestBody.isEmpty ? localized("（無）") : trace.requestBody
        let respHeaders = trace.responseHeaders.isEmpty ? localized("（無）") : formatHeaders(trace.responseHeaders)
        return """
        請求方法：\(trace.method)
        請求地址：\(trace.url)

        請求頭：
        \(reqHeaders)

        請求體：
        \(reqBody)

        響應狀態：\(codeText)

        響應頭：
        \(respHeaders)
        """
    }

    // MARK: Tab 4: 規則定義（可直接修改並保存）

    private var ruleDefinitionEditView: some View {
        Form {
            Section(header: Text(localized("當前階段規則（可直接修改）"))) {
                switch selectedTab {
                case .search, .fullPipeline:
                    ruleEditorField(localized("搜索 URL"), text: $currentSource.searchUrl)
                    ruleEditorField(localized("請求頭"), text: $currentSource.header)
                    ruleEditorField(localized("書籍列表"), text: $currentSource.ruleSearch.bookList)
                    ruleEditorField(localized("書名規則"), text: $currentSource.ruleSearch.name)
                    ruleEditorField(localized("作者規則"), text: $currentSource.ruleSearch.author)
                    ruleEditorField(localized("分類規則"), text: $currentSource.ruleSearch.kind)
                    ruleEditorField(localized("字數規則"), text: $currentSource.ruleSearch.wordCount)
                    ruleEditorField(localized("最新章節"), text: $currentSource.ruleSearch.lastChapter)
                    ruleEditorField(localized("簡介規則"), text: $currentSource.ruleSearch.intro)
                    ruleEditorField(localized("封面規則"), text: $currentSource.ruleSearch.coverUrl)
                    ruleEditorField(localized("詳情 URL"), text: $currentSource.ruleSearch.bookUrl)

                case .explore:
                    ruleEditorField(localized("發現 URL"), text: $currentSource.exploreUrl)
                    ruleEditorField(localized("請求頭"), text: $currentSource.header)
                    ruleEditorField(localized("書籍列表"), text: $currentSource.ruleExplore.bookList)
                    ruleEditorField(localized("書名規則"), text: $currentSource.ruleExplore.name)
                    ruleEditorField(localized("作者規則"), text: $currentSource.ruleExplore.author)
                    ruleEditorField(localized("簡介規則"), text: $currentSource.ruleExplore.intro)
                    ruleEditorField(localized("封面規則"), text: $currentSource.ruleExplore.coverUrl)
                    ruleEditorField(localized("詳情 URL"), text: $currentSource.ruleExplore.bookUrl)

                case .detail:
                    ruleEditorField(localized("預處理"), text: $currentSource.ruleBookInfo.initScript)
                    ruleEditorField(localized("書名規則"), text: $currentSource.ruleBookInfo.name)
                    ruleEditorField(localized("作者規則"), text: $currentSource.ruleBookInfo.author)
                    ruleEditorField(localized("簡介規則"), text: $currentSource.ruleBookInfo.intro)
                    ruleEditorField(localized("封面規則"), text: $currentSource.ruleBookInfo.coverUrl)
                    ruleEditorField(localized("目錄 URL"), text: $currentSource.ruleBookInfo.tocUrl)

                case .toc:
                    ruleEditorField(localized("目錄預處理"), text: $currentSource.ruleToc.preUpdateJs)
                    ruleEditorField(localized("章節列表"), text: $currentSource.ruleToc.chapterList)
                    ruleEditorField(localized("章節名稱"), text: $currentSource.ruleToc.chapterName)
                    ruleEditorField(localized("章節 URL"), text: $currentSource.ruleToc.chapterUrl)
                    ruleEditorField(localized("下一頁目錄"), text: $currentSource.ruleToc.nextTocUrl)

                case .content:
                    ruleEditorField(localized("正文規則"), text: $currentSource.ruleContent.content)
                    ruleEditorField(localized("標題規則"), text: $currentSource.ruleContent.title)
                    ruleEditorField(localized("淨化替換"), text: $currentSource.ruleContent.replaceRegex)
                    ruleEditorField(localized("下一頁正文"), text: $currentSource.ruleContent.nextContentUrl)
                    ruleEditorField(localized("請求頭"), text: $currentSource.header)
                }
            }

            Section {
                HStack(spacing: 12) {
                    Button {
                        saveEditedSource()
                    } label: {
                        Text(localized("保存規則"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        saveEditedSource()
                        resultTab = .result
                        Task { await runCurrentTab() }
                    } label: {
                        Text(localized("保存並重跑"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func ruleEditorField(_ title: String, text: Binding<String>) -> some View {
        let isFocused = (focusedRuleField == title)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(DSFont.caption.weight(.semibold))
                    .foregroundStyle(isFocused ? DSColor.accent : DSColor.textSecondary)
                Spacer()
                if isFocused {
                    Button(localized("完成")) {
                        focusedRuleField = nil
                    }
                    .font(DSFont.caption.weight(.medium))
                }
            }
            TextField(title, text: text, axis: .vertical)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(isFocused ? 8...22 : 1...5)
                .autocapitalization(.none)
                .disableAutocorrection(true)
                .focused($focusedRuleField, equals: title)
        }
        .padding(.vertical, 2)
    }

    private func saveEditedSource() {
        BookSourceStore.shared.update(currentSource)
        engine.updateSource(currentSource)
        copiedMessage = localized("來源規則已保存。")
        showCopiedAlert = true
    }

    // MARK: - Subviews & Helpers

    private func emptyPlaceholder(icon: String, text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(DSFont.largeTitle)
                .foregroundStyle(DSColor.textSecondary)
            Text(text)
                .font(DSFont.subheadline)
                .foregroundStyle(DSColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func networkKVRow(label: String, value: String, badgeColor: Color? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(DSFont.caption)
                .foregroundStyle(DSColor.textSecondary)
                .frame(width: 68, alignment: .leading)
            if let badgeColor {
                Text(value)
                    .font(DSFont.caption.weight(.semibold))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(badgeColor.opacity(0.14)))
            } else if value.count > 140 {
                ScrollView {
                    Text(value)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
            } else {
                Text(value)
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textPrimary)
                    .textSelection(.enabled)
            }
        }
    }

    private func formatHeaders(_ headers: [String: String]) -> String {
        headers.keys.sorted().map { "\($0): \(headers[$0] ?? "")" }.joined(separator: "\n")
    }

    private func stageBadgesRow(_ badges: [DebugStageBadge]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(badges) { badge in
                    HStack(spacing: 4) {
                        Image(systemName: iconName(for: badge.status))
                            .font(.system(size: 11, weight: .semibold))
                        Text(badge.durationText.isEmpty ? badge.title : "\(badge.title) \(badge.durationText)")
                            .font(DSFont.caption.weight(.medium))
                    }
                    .foregroundStyle(color(for: badge.status))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(color(for: badge.status).opacity(0.12)))
                }
            }
        }
    }

    private func detailPreviewRow(_ info: OnlineBook) -> some View {
        let fields = configuredDetailFields(for: info)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text(info.name.isEmpty ? localized("（未解析出書名）") : info.name)
                    .font(DSFont.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button(localized("測目錄")) {
                    let target = info.tocUrl.isEmpty ? info.bookUrl : info.tocUrl
                    tocURL = target
                    selectedTab = .toc
                    Task { await engine.runTOC(url: target) }
                }
                .font(DSFont.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
            }

            SelectableKeyValueTextView(fields: fields)
        }
        .padding(.vertical, 4)
    }

    private func configuredDetailFields(for info: OnlineBook) -> [(String, String)] {
        var rows: [(String, String)] = []
        let r = currentSource.ruleBookInfo
        if !r.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.name.isEmpty {
            rows.append((localized("書名"), info.name))
        }
        if !r.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.author.isEmpty {
            rows.append((localized("作者"), info.author))
        }
        if !r.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.kind.isEmpty {
            rows.append((localized("分類"), info.kind))
        }
        if !r.wordCount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.wordCount.isEmpty {
            rows.append((localized("字數"), info.wordCount))
        }
        if !r.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.lastChapter.isEmpty {
            rows.append((localized("最新章"), info.lastChapter))
        }
        if !r.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.coverUrl.isEmpty {
            rows.append((localized("封面"), info.coverUrl))
        }
        if !r.intro.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.intro.isEmpty {
            rows.append((localized("簡介"), info.intro))
        }
        if !r.tocUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !info.tocUrl.isEmpty {
            rows.append((localized("目錄URL"), info.tocUrl))
        }
        return rows
    }

    private func chapterResultRow(_ ch: OnlineChapterRef) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ch.title)
                    .font(DSFont.subheadline)
                    .foregroundStyle(DSColor.textPrimary)
                    .lineLimit(1)
                Text(ch.url)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Button(localized("測正文")) {
                contentURL = ch.url
                selectedTab = .content
                Task { await engine.runContent(url: ch.url, runtimeVariables: ch.runtimeVariables) }
            }
            .font(DSFont.caption.weight(.medium))
            .buttonStyle(.bordered)
        }
    }

    private func contentPreviewRow(_ content: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SelectableProcessTextView(
                text: content,
                isScrollEnabled: true,
                font: UIFont.preferredFont(forTextStyle: .footnote),
                contentInset: UIEdgeInsets(top: 4, left: 0, bottom: 8, right: 0)
            )
            .frame(minHeight: 220, maxHeight: 420)

            HStack {
                Button(localized("全螢幕查看正文")) {
                    fullTextSheet = FullTextDetail(title: localized("正文完整內容"), text: content)
                }
                .font(DSFont.caption.weight(.medium))
                .buttonStyle(.bordered)

                Button(localized("複製正文")) {
                    UIPasteboard.general.string = content
                    copiedMessage = localized("正文已複製到剪貼簿。")
                    showCopiedAlert = true
                }
                .font(DSFont.caption.weight(.medium))
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }

    private func iconName(for status: DebugStageBadge.Status) -> String {
        switch status {
        case .running: return "hourglass"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error:   return "xmark.circle.fill"
        }
    }

    private func color(for status: DebugStageBadge.Status) -> Color {
        switch status {
        case .running: return DSColor.accent
        case .success: return .green
        case .warning: return .orange
        case .error:   return .red
        }
    }

    private func runCurrentTab() async {
        selectedBookIndex = 0
        showAllBooks = false
        switch selectedTab {
        case .search:
            saveRecentKeyword(keyword)
            await engine.runSearch(keyword: keyword, page: page)
        case .explore:
            await engine.runExplore(ruleUrl: exploreURL, title: selectedExploreTitle, page: page)
        case .detail:
            await engine.runBookInfo(url: detailURL)
        case .toc:
            await engine.runTOC(url: tocURL)
        case .content:
            await engine.runContent(url: contentURL)
        case .fullPipeline:
            saveRecentKeyword(keyword)
            await engine.runFullPipeline(keyword: keyword)
        }
    }

    private func saveRecentKeyword(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = recentKeywords.filter { $0 != trimmed }
        list.insert(trimmed, at: 0)
        if list.count > 4 { list = Array(list.prefix(4)) }
        recentKeywords = list
        UserDefaults.standard.set(list, forKey: Self.recentKeywordsKey)
    }

    // MARK: - Non-Text Source Notice (有聲書 / 漫畫 / 流媒體)

    private struct NonTextSourceNotice {
        let icon: String
        let title: String
        let hint: String
    }

    private func resolvedMediaNotice(for content: String?) -> NonTextSourceNotice? {
        if let byType = nonTextSourceNotice {
            return byType
        }
        guard let raw = content?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower.contains("<img ") || lower.contains("<img\n") {
            return NonTextSourceNotice(
                icon: "photo.on.rectangle.angled",
                title: localized("漫畫／圖片內容"),
                hint: localized("檢測到正文結果為漫畫圖片標籤，而非純文字章節。")
            )
        }
        let lines = raw.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }
        if lines.count <= 3, let first = lines.first?.lowercased(),
           first.hasPrefix("http://") || first.hasPrefix("https://") {
            if first.contains(".mp3") || first.contains(".m4a") || first.contains(".aac") || first.contains(".flac") || first.contains("/sound/") {
                return NonTextSourceNotice(
                    icon: "headphones",
                    title: localized("有聲書（音頻流）"),
                    hint: localized("檢測到正文結果為音頻播放地址，而非純文字章節。")
                )
            }
            if first.contains(".m3u8") || first.contains(".mp4") || first.contains(".flv") {
                return NonTextSourceNotice(
                    icon: "play.rectangle.fill",
                    title: localized("流媒體／音視頻地址"),
                    hint: localized("檢測到正文結果為流媒體播放地址，而非純文字章節。")
                )
            }
        }
        return nil
    }

    private var nonTextSourceNotice: NonTextSourceNotice? {
        switch currentSource.bookSourceType {
        case 1:
            return NonTextSourceNotice(
                icon: "headphones",
                title: localized("有聲書書源（音頻流）"),
                hint: localized("當前書源為有聲書，正文規則用於解析音頻流或播放地址，而非純文字章節。")
            )
        case 2:
            return NonTextSourceNotice(
                icon: "photo.on.rectangle.angled",
                title: localized("漫畫／圖片書源"),
                hint: localized("當前書源為漫畫／圖片類型，正文規則用於解析圖片地址列表，而非純文字章節。")
            )
        case 3:
            return NonTextSourceNotice(
                icon: "doc.fill",
                title: localized("文件／文檔書源"),
                hint: localized("當前書源為文件類型，正文結果可能為文檔資源或下載地址。")
            )
        case 4:
            return NonTextSourceNotice(
                icon: "play.rectangle.fill",
                title: localized("視頻／流媒體書源"),
                hint: localized("當前書源為流媒體類型，正文規則用於解析視頻流地址，而非純文字章節。")
            )
        default:
            return nil
        }
    }

    private func contentSectionHeader(_ content: String) -> String {
        switch currentSource.bookSourceType {
        case 1: return localized("音頻流解析結果（\(content.count) 字符）")
        case 2: return localized("漫畫圖片解析結果（\(content.count) 字符）")
        case 4: return localized("流媒體地址解析結果（\(content.count) 字符）")
        default: return localized("正文內容（\(content.count) 字符）")
        }
    }

    private func nonTextMediaSubtitle(content: String?) -> String {
        guard let content, !content.isEmpty else {
            return localized("無純文字正文可預覽")
        }
        let imgCount = content.lowercased().components(separatedBy: "<img").count - 1
        if currentSource.bookSourceType == 2 || imgCount > 0 {
            if imgCount > 0 {
                return localized("已解析到漫畫圖片（約 \(imgCount) 張）")
            }
            let lineCount = content.split(separator: "\n").count
            return localized("已解析到漫畫圖片地址（約 \(max(1, lineCount)) 項）")
        }
        switch currentSource.bookSourceType {
        case 1:
            return localized("已解析到音頻流地址（\(content.count) 字符）")
        case 3:
            return localized("已解析到文件資源地址（\(content.count) 字符）")
        case 4:
            return localized("已解析到流媒體地址（\(content.count) 字符）")
        default:
            return localized("已解析到媒體流地址（\(content.count) 字符）")
        }
    }

    private func nonTextMediaNoticeCard(media: NonTextSourceNotice, badges: [DebugStageBadge], content: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !badges.isEmpty {
                    stageBadgesRow(badges)
                }

                nonTextMediaInnerCard(media: media, content: content)
            }
            .padding(14)
        }
        .background(DSColor.background)
    }

    private func nonTextMediaInnerCard(media: NonTextSourceNotice, content: String?) -> some View {
        let trimmed = (content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: media.icon)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(DSColor.accent)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(DSColor.accent.opacity(0.12)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(media.title)
                                .font(DSFont.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.textPrimary)
                            Text(nonTextMediaSubtitle(content: trimmed))
                                .font(DSFont.caption)
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }

                    if !trimmed.isEmpty {
                        ScrollView {
                            Text(String(trimmed.prefix(3000)))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(DSColor.textPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(minHeight: 72, maxHeight: 170)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(DSColor.background)
                        )
                    } else {
                        Text(media.hint)
                            .font(DSFont.caption)
                            .foregroundStyle(DSColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        if !trimmed.isEmpty {
                            Button {
                                fullTextSheet = FullTextDetail(title: media.title, text: trimmed)
                            } label: {
                                Label(localized("全螢幕查看正文"), systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(DSFont.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                UIPasteboard.general.string = trimmed
                                copiedMessage = localized("解析結果已複製到剪貼簿。")
                                showCopiedAlert = true
                            } label: {
                                Label(localized("複製正文"), systemImage: "doc.on.doc")
                                    .font(DSFont.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button {
                                resultTab = .process
                            } label: {
                                Label(localized("查看解析過程"), systemImage: "list.bullet.rectangle")
                                    .font(DSFont.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                resultTab = .network
                            } label: {
                                Label(localized("查看請求與響應"), systemImage: "network")
                                    .font(DSFont.caption.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }
}

private struct SelectableProcessTextView: UIViewRepresentable {
    let text: String
    var isScrollEnabled: Bool = true
    var font: UIFont = UIFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    var contentInset: UIEdgeInsets = UIEdgeInsets(top: 12, left: 10, bottom: 20, right: 10)

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = isScrollEnabled
        tv.alwaysBounceVertical = isScrollEnabled
        tv.backgroundColor = .clear
        tv.dataDetectorTypes = []
        tv.font = font
        tv.textColor = UIColor.label
        tv.textContainerInset = contentInset
        tv.textContainer.lineFragmentPadding = 0
        if !isScrollEnabled {
            tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            tv.setContentHuggingPriority(.required, for: .vertical)
        }
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        if uiView.font != font {
            uiView.font = font
        }
        if uiView.textContainerInset != contentInset {
            uiView.textContainerInset = contentInset
        }
        if uiView.isScrollEnabled != isScrollEnabled {
            uiView.isScrollEnabled = isScrollEnabled
            uiView.alwaysBounceVertical = isScrollEnabled
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard !isScrollEnabled else { return nil }
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let target = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let fit = uiView.sizeThatFits(target)
        return CGSize(width: width, height: ceil(fit.height))
    }
}

private struct SelectableKeyValueTextView: UIViewRepresentable {
    let fields: [(String, String)]

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.dataDetectorTypes = []
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.required, for: .vertical)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        uiView.attributedText = buildAttributedText(fields: fields)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let target = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        let fit = uiView.sizeThatFits(target)
        return CGSize(width: width, height: ceil(fit.height))
    }

    private func buildAttributedText(fields: [(String, String)]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let labelFont = UIFont.preferredFont(forTextStyle: .caption1)
        let valueFont = UIFont.preferredFont(forTextStyle: .caption1)
        let tabLocation: CGFloat = 68

        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: tabLocation)]
        paragraph.defaultTabInterval = tabLocation
        paragraph.headIndent = tabLocation
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 5

        for (index, item) in fields.enumerated() {
            let (label, rawValue) = item
            let isEmpty = rawValue.isEmpty
            let displayValue = isEmpty ? localized("（空）") : rawValue

            let labelAttr = NSAttributedString(
                string: "\(label)\t",
                attributes: [
                    .font: labelFont,
                    .foregroundColor: UIColor.secondaryLabel,
                    .paragraphStyle: paragraph
                ]
            )
            let suffix = index == fields.count - 1 ? "" : "\n"
            let valueAttr = NSAttributedString(
                string: "\(displayValue)\(suffix)",
                attributes: [
                    .font: valueFont,
                    .foregroundColor: isEmpty ? UIColor.systemOrange : UIColor.label,
                    .paragraphStyle: paragraph
                ]
            )
            result.append(labelAttr)
            result.append(valueAttr)
        }
        return result
    }
}

private struct SelectableAttributedTextView: UIViewRepresentable {
    let attributedText: NSAttributedString
    var scrollToRange: NSRange? = nil
    var scrollToken: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = true
        tv.alwaysBounceVertical = true
        tv.backgroundColor = .clear
        tv.dataDetectorTypes = []
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 20, right: 10)
        tv.textContainer.lineFragmentPadding = 0
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let currentOffset = uiView.contentOffset
        if uiView.attributedText != attributedText {
            uiView.attributedText = attributedText
            uiView.setContentOffset(currentOffset, animated: false)
        }
        if context.coordinator.lastScrollToken != scrollToken {
            context.coordinator.lastScrollToken = scrollToken
            if let range = scrollToRange,
               range.location != NSNotFound,
               range.location + range.length <= uiView.textStorage.length {
                uiView.scrollRangeToVisible(range)
            }
        }
    }

    final class Coordinator {
        var lastScrollToken: Int = 0
    }
}

private struct DebugFullTextSheetView: View {
    let title: String
    let rawText: String
    let isSourceCode: Bool
    let onCopy: (String) -> Void
    let onDismiss: () -> Void

    @State private var baseAttributed: NSAttributedString?
    @State private var displayAttributed: NSAttributedString?
    @State private var copyableText: String
    @State private var searchQuery: String = ""
    @State private var matchRanges: [NSRange] = []
    @State private var activeMatchIndex: Int = 0
    @State private var scrollToken: Int = 0

    init(
        title: String,
        rawText: String,
        isSourceCode: Bool,
        onCopy: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.rawText = rawText
        self.isSourceCode = isSourceCode
        self.onCopy = onCopy
        self.onDismiss = onDismiss
        _copyableText = State(initialValue: rawText)
    }

    private var activeScrollRange: NSRange? {
        guard matchRanges.indices.contains(activeMatchIndex) else { return nil }
        return matchRanges[activeMatchIndex]
    }

    var body: some View {
        NavigationStack {
            Group {
                if isSourceCode {
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField(localized("搜索關鍵字…"), text: $searchQuery)
                                    .font(DSFont.caption)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.search)
                                    .onSubmit { jumpMatch(delta: 1) }
                                if !searchQuery.isEmpty {
                                    Button {
                                        searchQuery = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            )

                            if !searchQuery.isEmpty {
                                Text(matchRanges.isEmpty ? "0/0" : "\(activeMatchIndex + 1)/\(matchRanges.count)")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 38)

                                Button { jumpMatch(delta: -1) } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(matchRanges.isEmpty)

                                Button { jumpMatch(delta: 1) } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(matchRanges.isEmpty)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)

                        if let rendered = displayAttributed {
                            SelectableAttributedTextView(
                                attributedText: rendered,
                                scrollToRange: activeScrollRange,
                                scrollToken: scrollToken
                            )
                            .background(Color(uiColor: .systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.blue.opacity(0.45), lineWidth: 1)
                            )
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        } else {
                            ProgressView(localized("正在排版…"))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
                } else {
                    SelectableProcessTextView(
                        text: rawText,
                        isScrollEnabled: true,
                        font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                        contentInset: UIEdgeInsets(top: 14, left: 14, bottom: 24, right: 14)
                    )
                    .background(DSColor.background)
                }
            }
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(localized("關閉"), action: onDismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = copyableText
                        onCopy(localized("完整內容已複製到剪貼簿。"))
                    } label: {
                        Label(localized("全選複製"), systemImage: "doc.on.doc")
                    }
                }
            }
            .task(id: isSourceCode ? rawText : "") {
                guard isSourceCode else { return }
                let input = rawText
                let result = await Task.detached(priority: .userInitiated) {
                    DebugSourceHighlighter.formatAndHighlight(input)
                }.value
                self.copyableText = result.plainText
                self.baseAttributed = result.attributed
                self.applySearchHighlights(query: searchQuery, jumpToFirst: false)
            }
            .onChange(of: searchQuery) { _, newValue in
                applySearchHighlights(query: newValue, jumpToFirst: true)
            }
        }
    }

    private func jumpMatch(delta: Int) {
        guard !matchRanges.isEmpty else { return }
        activeMatchIndex = (activeMatchIndex + delta + matchRanges.count) % matchRanges.count
        applySearchHighlights(query: searchQuery, jumpToFirst: false, scrollToActive: true)
    }

    private func applySearchHighlights(query: String, jumpToFirst: Bool, scrollToActive: Bool = false) {
        guard let base = baseAttributed else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            matchRanges = []
            activeMatchIndex = 0
            displayAttributed = base
            return
        }

        let nsText = base.string as NSString
        var ranges: [NSRange] = []
        var searchLocation = 0
        let length = nsText.length
        while searchLocation < length {
            let remaining = NSRange(location: searchLocation, length: length - searchLocation)
            let found = nsText.range(of: trimmed, options: [.caseInsensitive], range: remaining)
            if found.location == NSNotFound { break }
            ranges.append(found)
            searchLocation = found.location + max(found.length, 1)
            if ranges.count >= 500 { break }
        }

        matchRanges = ranges
        if jumpToFirst {
            activeMatchIndex = 0
        } else if activeMatchIndex >= ranges.count {
            activeMatchIndex = max(0, ranges.count - 1)
        }

        let mutable = NSMutableAttributedString(attributedString: base)
        let matchBG = UIColor.systemYellow.withAlphaComponent(0.35)
        let activeBG = UIColor.systemOrange.withAlphaComponent(0.6)
        for (idx, range) in ranges.enumerated() {
            mutable.addAttribute(.backgroundColor, value: idx == activeMatchIndex ? activeBG : matchBG, range: range)
        }
        displayAttributed = mutable
        if (jumpToFirst || scrollToActive) && !ranges.isEmpty {
            scrollToken += 1
        }
    }
}

private enum DebugSourceHighlighter {
    struct Output: @unchecked Sendable {
        let plainText: String
        let attributed: NSAttributedString
    }

    private static let highlightLimit = 250_000

    static func formatAndHighlight(_ raw: String) -> Output {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseFont = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3

        // 1. Try JSON pretty-print + semantic syntax coloring (matches Fig. 3 palette)
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
               let prettyData = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes]),
               let pretty = String(data: prettyData, encoding: .utf8) {
                let attributed = makeBaseAttributed(pretty, font: baseFont, paragraph: paragraph)
                if pretty.count <= highlightLimit {
                    applyJSONHighlighting(to: attributed, text: pretty)
                }
                return Output(plainText: pretty, attributed: attributed)
            }
        }

        // 2. HTML / XML: preserve original indentation & newlines + tag/attr coloring
        let attributed = makeBaseAttributed(raw, font: baseFont, paragraph: paragraph)
        if raw.count <= highlightLimit && trimmed.contains("<") && trimmed.contains(">") {
            applyHTMLHighlighting(to: attributed, text: raw)
        }
        return Output(plainText: raw, attributed: attributed)
    }

    private static func makeBaseAttributed(_ text: String, font: UIFont, paragraph: NSParagraphStyle) -> NSMutableAttributedString {
        NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph
            ]
        )
    }

    private static func applyJSONHighlighting(to attr: NSMutableAttributedString, text: String) {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        let braceColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.52, green: 0.85, blue: 0.36, alpha: 1) : UIColor(red: 0.30, green: 0.58, blue: 0.12, alpha: 1) }
        let bracketColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.45, green: 0.68, blue: 1.0, alpha: 1) : UIColor(red: 0.16, green: 0.32, blue: 0.85, alpha: 1) }
        let keyColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.48, blue: 0.48, alpha: 1) : UIColor(red: 0.65, green: 0.08, blue: 0.08, alpha: 1) }
        let stringColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.48, green: 0.80, blue: 0.78, alpha: 1) : UIColor(red: 0.22, green: 0.44, blue: 0.44, alpha: 1) }
        let literalColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.58, green: 0.75, blue: 1.0, alpha: 1) : UIColor(red: 0.12, green: 0.38, blue: 0.65, alpha: 1) }

        // Braces { }
        applyRegex("[{}]", in: nsText, range: fullRange, to: attr, color: braceColor)
        // Brackets [ ]
        applyRegex("[\\[\\]]", in: nsText, range: fullRange, to: attr, color: bracketColor)
        // String values (all double-quoted strings first)
        applyRegex("\"(?:\\\\.|[^\"\\\\])*\"", in: nsText, range: fullRange, to: attr, color: stringColor)
        // Object keys (double-quoted string followed by :)
        applyRegex("(\"(?:\\\\.|[^\"\\\\])*\")\\s*:", in: nsText, range: fullRange, to: attr, color: keyColor, group: 1)
        // Numbers, booleans, null (standalone tokens not inside quotes handled coarsely after strings)
        if let regex = try? NSRegularExpression(pattern: "(?<=[:,\\[\\s])(-?\\d+(?:\\.\\d+)?(?:[eE][+-]?\\d+)?|true|false|null)(?=[,\\]\\}\\s]|$)") {
            for match in regex.matches(in: text, range: fullRange) {
                let r = match.range(at: 1)
                if let existing = attr.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? UIColor,
                   existing == stringColor || existing == keyColor {
                    continue
                }
                attr.addAttribute(.foregroundColor, value: literalColor, range: r)
            }
        }
    }

    private static func applyHTMLHighlighting(to attr: NSMutableAttributedString, text: String) {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        let tagColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.48, blue: 0.48, alpha: 1) : UIColor(red: 0.65, green: 0.08, blue: 0.08, alpha: 1) }
        let angleColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.45, green: 0.68, blue: 1.0, alpha: 1) : UIColor(red: 0.16, green: 0.32, blue: 0.85, alpha: 1) }
        let attrNameColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.88, green: 0.68, blue: 0.38, alpha: 1) : UIColor(red: 0.56, green: 0.32, blue: 0.05, alpha: 1) }
        let attrValueColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.48, green: 0.80, blue: 0.78, alpha: 1) : UIColor(red: 0.22, green: 0.44, blue: 0.44, alpha: 1) }
        let commentColor = UIColor.secondaryLabel

        guard let tagRegex = try? NSRegularExpression(pattern: "<!--.*?-->|</?[A-Za-z][A-Za-z0-9:_-]*(?:\\s+[^>]*)?/?>", options: [.dotMatchesLineSeparators]) else {
            return
        }
        let nameRegex = try? NSRegularExpression(pattern: "^(</?)([A-Za-z][A-Za-z0-9:_-]*)")
        let closeRegex = try? NSRegularExpression(pattern: "(/?>)$")
        let attrRegex = try? NSRegularExpression(pattern: "([A-Za-z_:][A-Za-z0-9._:-]*)(\\s*=\\s*)(\"[^\"]*\"|'[^']*'|[^\\s>]+)")

        for match in tagRegex.matches(in: text, range: fullRange) {
            let tagRange = match.range
            let tagStr = nsText.substring(with: tagRange)
            if tagStr.hasPrefix("<!--") {
                attr.addAttribute(.foregroundColor, value: commentColor, range: tagRange)
                continue
            }
            let localRange = NSRange(location: 0, length: (tagStr as NSString).length)
            if let m = nameRegex?.firstMatch(in: tagStr, range: localRange) {
                attr.addAttribute(.foregroundColor, value: angleColor, range: NSRange(location: tagRange.location + m.range(at: 1).location, length: m.range(at: 1).length))
                attr.addAttribute(.foregroundColor, value: tagColor, range: NSRange(location: tagRange.location + m.range(at: 2).location, length: m.range(at: 2).length))
            }
            if let m = closeRegex?.firstMatch(in: tagStr, range: localRange) {
                attr.addAttribute(.foregroundColor, value: angleColor, range: NSRange(location: tagRange.location + m.range(at: 1).location, length: m.range(at: 1).length))
            }
            if let attrMatches = attrRegex?.matches(in: tagStr, range: localRange) {
                for am in attrMatches {
                    attr.addAttribute(.foregroundColor, value: attrNameColor, range: NSRange(location: tagRange.location + am.range(at: 1).location, length: am.range(at: 1).length))
                    attr.addAttribute(.foregroundColor, value: attrValueColor, range: NSRange(location: tagRange.location + am.range(at: 3).location, length: am.range(at: 3).length))
                }
            }
        }
    }

    private static func applyRegex(
        _ pattern: String,
        in nsText: NSString,
        range: NSRange,
        to attr: NSMutableAttributedString,
        color: UIColor,
        group: Int = 0
    ) {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let str = nsText as String
        for match in regex.matches(in: str, range: range) {
            let r = match.range(at: group)
            if r.location != NSNotFound {
                attr.addAttribute(.foregroundColor, value: color, range: r)
            }
        }
    }
}


private enum DebugTextSelectionHelper {
    @MainActor
    static func clearActiveSelection(exceptTapAt pointInWindow: CGPoint? = nil, in window: UIWindow? = nil) {
        let targetWindow = window ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        guard let root = targetWindow?.rootViewController?.view else { return }
        if let tv = findActiveSelectableTextView(in: root) {
            if let pt = pointInWindow, let targetWindow {
                let localPt = tv.convert(pt, from: targetWindow)
                if tv.bounds.contains(localPt) {
                    return
                }
            }
            tv.selectedTextRange = nil
            tv.resignFirstResponder()
        }
    }

    @MainActor
    private static func findActiveSelectableTextView(in view: UIView) -> UITextView? {
        if let tv = view as? UITextView, tv.isSelectable, !tv.isEditable {
            if tv.isFirstResponder || (tv.selectedTextRange.map { !$0.isEmpty } ?? false) {
                return tv
            }
        }
        for sub in view.subviews {
            if let found = findActiveSelectableTextView(in: sub) {
                return found
            }
        }
        return nil
    }
}

private struct OutsideTapSelectionDismisser: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            context.coordinator.attachIfNeeded(to: uiView.window)
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var attachedWindow: UIWindow?
        private var recognizer: UITapGestureRecognizer?

        func attachIfNeeded(to window: UIWindow?) {
            guard let window, attachedWindow !== window else { return }
            detach()
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            attachedWindow = window
            recognizer = tap
        }

        func detach() {
            if let window = attachedWindow, let recognizer {
                window.removeGestureRecognizer(recognizer)
            }
            attachedWindow = nil
            recognizer = nil
        }

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let window = attachedWindow else { return }
            let location = gesture.location(in: window)
            Task { @MainActor in
                DebugTextSelectionHelper.clearActiveSelection(exceptTapAt: location, in: window)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
