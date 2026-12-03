import SwiftUI
import UIKit

/// Full per-rule book source debugger.
/// Supports 6 stages: Search / Explore / Detail / TOC / Content / Full Pipeline.
struct BookSourceRuleDebugView: View {

    @State private var currentSource: BookSource
    @StateObject private var engine: BookSourceDebugEngine

    @State private var selectedTab: DebugTab = .search
    @State private var keyword: String = ""
    @State private var exploreURL: String = ""
    @State private var selectedExploreTitle: String = ""
    @State private var detailURL: String = ""
    @State private var tocURL: String = ""
    @State private var contentURL: String = ""
    @State private var page: Int = 1

    @State private var logFilter: LogFilter = .all
    @State private var showRuleDefinition = false
    @State private var showCopiedAlert = false
    @State private var copiedMessage = localized("除錯紀錄已複製到剪貼簿。")
    @State private var showEditSheet = false
    @State private var showVariablesSheet = false
    @State private var fullTextSheet: FullTextDetail? = nil
    @State private var recentKeywords: [String] = []

    @Environment(\.dismiss) private var dismiss
    @Bindable private var gs = GlobalSettings.shared

    private static let recentKeywordsKey = "yd_source_debug_recent_keywords"
    private static let presetKeywords = ["凡人", "遮天", "我的", "鬥破"]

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

    enum LogFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case warningsAndErrors = "僅警告與錯誤"
        case resultsOnly = "僅結果"
        var id: String { rawValue }
    }

    struct FullTextDetail: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    /// `initialTab` and `initialURL` open it on one stage with its input filled in — the
    /// reader's 調試正文 opens 正文 with the chapter on screen.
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

    private var filteredLogs: [DebugLogEntry] {
        let entries = activeSnapshot.logs
        switch logFilter {
        case .all:
            return entries
        case .warningsAndErrors:
            return entries.filter { $0.level == .warning || $0.level == .error }
        case .resultsOnly:
            return entries.filter { $0.level == .success || $0.level == .warning || $0.level == .error }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                stageTabBar
                inputArea
                Divider()
                contentBody
            }
            .background(DSColor.background)
            .navigationTitle(currentSource.bookSourceName.isEmpty ? localized("來源配置調試") : currentSource.bookSourceName)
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
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showEditSheet = true
                        } label: {
                            Label(localized("編輯來源配置"), systemImage: "square.and.pencil")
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
                if newTab == .explore {
                    Task { await engine.loadExploreCategoriesIfNeeded() }
                }
            }
            .alert(localized("已複製"), isPresented: $showCopiedAlert) {
                Button(localized("好"), role: .cancel) {}
            } message: {
                Text(copiedMessage)
            }
            .sheet(isPresented: $showEditSheet) {
                AdaptiveSheetContainer(maxWidth: DSLayout.readableExpandedWidth) {
                    BookSourceEditView(source: currentSource) { updated in
                        currentSource = updated
                        BookSourceStore.shared.update(updated)
                        engine.updateSource(updated)
                    }
                }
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
            .sheet(item: $fullTextSheet) { item in
                NavigationStack {
                    ScrollView {
                        Text(item.text)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(DSColor.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                    .background(DSColor.background)
                    .navigationTitle(item.title)
                    .toolbarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(localized("關閉")) { fullTextSheet = nil }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                UIPasteboard.general.string = item.text
                                copiedMessage = localized("完整內容已複製到剪貼簿。")
                                showCopiedAlert = true
                            } label: {
                                Label(localized("複製"), systemImage: "doc.on.doc")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Stage Tab Bar

    private var stageTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DebugTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(localized(tab.rawValue))
                            .font(isSelected ? DSFont.subheadline.weight(.semibold) : DSFont.subheadline)
                            .foregroundStyle(isSelected ? AnyShapeStyle(DSColor.textOnAccent) : AnyShapeStyle(DSColor.textPrimary))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(isSelected ? DSColor.accent : Color(uiColor: .tertiarySystemFill))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(DSColor.background)
    }

    // MARK: - Input Area

    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if selectedTab == .search || selectedTab == .fullPipeline {
                HStack(spacing: 8) {
                    TextField(
                        selectedTab == .fullPipeline
                            ? localized("全流程：輸入關鍵字（搜索→詳情→目錄→正文）")
                            : localized("搜索關鍵字"),
                        text: $keyword
                    )
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await runCurrentTab() }
                    }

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
                        .onSubmit {
                            Task { await runCurrentTab() }
                        }

                    Button {
                        if let pasted = UIPasteboard.general.string {
                            activeURLBinding.wrappedValue = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Text(localized("貼上"))
                            .font(DSFont.caption)
                    }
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
                }
            }

            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showRuleDefinition.toggle()
                    }
                } label: {
                    Label(
                        showRuleDefinition ? localized("收起規則定義") : localized("規則定義"),
                        systemImage: showRuleDefinition ? "chevron.up.circle" : "doc.text.magnifyingglass"
                    )
                    .font(DSFont.caption.weight(.medium))
                }
                .buttonStyle(.bordered)

                Button {
                    engine.clear(stage: selectedTab.stageKey)
                } label: {
                    Label(localized("清空"), systemImage: "trash")
                        .font(DSFont.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.bordered)
                .disabled(activeSnapshot.logs.isEmpty)

                Spacer()

                Button {
                    Task { await runCurrentTab() }
                } label: {
                    if engine.isRunning {
                        ProgressView().tint(DSColor.textOnAccent)
                            .padding(.horizontal, 12)
                    } else {
                        Label(localized("執行"), systemImage: "play.fill")
                            .padding(.horizontal, 12)
                    }
                }
                .buttonStyle(.onAccentProminent(working: engine.isRunning, title: Text(localized("執行"))))
            }

            if showRuleDefinition {
                ruleDefinitionCard
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .background(DSColor.background)
    }

    private var keywordChipsRow: some View {
        let merged = Array(NSOrderedSet(array: recentKeywords + Self.presetKeywords)).compactMap { $0 as? String }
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

                Button {
                    if let pasted = UIPasteboard.general.string {
                        exploreURL = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } label: {
                    Text(localized("貼上"))
                        .font(DSFont.caption)
                }
                .buttonStyle(.bordered)

                Stepper("P\(page)", value: $page, in: 1...999)
                    .fixedSize()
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

    // MARK: - Rule Definition Card (书源规则定义)

    private var ruleDefinitionCard: some View {
        let rows = ruleDefinitionRows(for: selectedTab)
        return VStack(alignment: .leading, spacing: 6) {
            Text(localized("當前階段規則定義"))
                .font(DSFont.caption.weight(.semibold))
                .foregroundStyle(DSColor.textSecondary)

            ForEach(rows, id: \.0) { label, value in
                HStack(alignment: .top, spacing: 8) {
                    Text(label)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                        .frame(width: 72, alignment: .leading)
                    Text(value.isEmpty ? "（未設置）" : value)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(value.isEmpty ? DSColor.textSecondary : DSColor.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
    }

    private func ruleDefinitionRows(for tab: DebugTab) -> [(String, String)] {
        switch tab {
        case .search, .fullPipeline:
            return [
                ("搜索 URL", currentSource.searchUrl),
                ("請求頭", currentSource.header),
                ("書籍列表", currentSource.ruleSearch.bookList),
                ("書名／作者", "\(currentSource.ruleSearch.name) ｜ \(currentSource.ruleSearch.author)"),
                ("詳情 URL", currentSource.ruleSearch.bookUrl),
            ]
        case .explore:
            return [
                ("發現 URL", currentSource.exploreUrl),
                ("請求頭", currentSource.header),
                ("書籍列表", currentSource.ruleExplore.bookList),
                ("書名／作者", "\(currentSource.ruleExplore.name) ｜ \(currentSource.ruleExplore.author)"),
                ("詳情 URL", currentSource.ruleExplore.bookUrl),
            ]
        case .detail:
            return [
                ("詳情預處理", currentSource.ruleBookInfo.initScript),
                ("書名／作者", "\(currentSource.ruleBookInfo.name) ｜ \(currentSource.ruleBookInfo.author)"),
                ("簡介規則", currentSource.ruleBookInfo.intro),
                ("封面規則", currentSource.ruleBookInfo.coverUrl),
                ("目錄 URL", currentSource.ruleBookInfo.tocUrl),
            ]
        case .toc:
            return [
                ("目錄預處理", currentSource.ruleToc.preUpdateJs),
                ("章節列表", currentSource.ruleToc.chapterList),
                ("章節名稱", currentSource.ruleToc.chapterName),
                ("章節 URL", currentSource.ruleToc.chapterUrl),
                ("下一頁目錄", currentSource.ruleToc.nextTocUrl),
            ]
        case .content:
            return [
                ("正文規則", currentSource.ruleContent.content),
                ("標題規則", currentSource.ruleContent.title),
                ("淨化替換", currentSource.ruleContent.replaceRegex),
                ("下一頁正文", currentSource.ruleContent.nextContentUrl),
                ("請求頭", currentSource.header),
            ]
        }
    }

    // MARK: - Content Body

    @ViewBuilder
    private var contentBody: some View {
        let snap = activeSnapshot
        if snap.logs.isEmpty && snap.books.isEmpty && snap.bookInfo == nil && snap.chapters.isEmpty && snap.contentText == nil {
            VStack(spacing: 12) {
                Image(systemName: "ladybug")
                    .font(DSFont.largeTitle)
                    .foregroundStyle(DSColor.textSecondary)
                Text(localized("輸入條件后點擊「執行」開始調試"))
                    .font(DSFont.subheadline)
                    .foregroundStyle(DSColor.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                if !snap.badges.isEmpty {
                    Section {
                        stageBadgesRow(snap.badges)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(DSColor.background)
                }

                if !snap.books.isEmpty {
                    Section(header: Text(booksSectionTitle(snap))) {
                        ForEach(snap.books.prefix(3)) { book in
                            bookResultRow(book)
                        }
                    }
                }

                if let info = snap.bookInfo {
                    Section(header: Text(localized("書籍詳情預覽"))) {
                        detailPreviewRow(info)
                    }
                }

                if !snap.chapters.isEmpty {
                    Section(header: Text(chaptersSectionTitle(snap))) {
                        ForEach(snap.chapters.prefix(10)) { ch in
                            chapterResultRow(ch)
                        }
                    }
                }

                if let content = snap.contentText, !content.isEmpty {
                    Section(header: Text(localized("正文預覽（\(content.count) 字符）"))) {
                        contentPreviewRow(content)
                    }
                }

                Section {
                    logFilterRow
                    ForEach(filteredLogs) { entry in
                        DebugLogRow(entry: entry) {
                            fullTextSheet = FullTextDetail(title: entry.step, text: entry.plainText)
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    }
                } header: {
                    Text(localized("執行日誌（\(filteredLogs.count)）"))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func booksSectionTitle(_ snap: DebugStageSnapshot) -> String {
        if let total = snap.totalCount {
            return localized("書籍結果（共 \(total) 本，默認展示前 3 本）")
        }
        return localized("書籍結果（前 3 本）")
    }

    private func chaptersSectionTitle(_ snap: DebugStageSnapshot) -> String {
        if let total = snap.totalCount {
            return localized("章節目錄（共 \(total) 章，默認展示前 10 章）")
        }
        return localized("章節目錄（前 10 章）")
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
                    .background(
                        Capsule()
                            .fill(color(for: badge.status).opacity(0.12))
                    )
                }
            }
        }
    }

    private func bookResultRow(_ book: OnlineBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name)
                        .font(DSFont.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.textPrimary)
                    Text(book.author.isEmpty ? localized("未知作者") : book.author)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Button(localized("測詳情")) {
                        detailURL = book.bookUrl
                        selectedTab = .detail
                        Task { await engine.runBookInfo(url: book.bookUrl) }
                    }
                    .font(DSFont.caption.weight(.medium))
                    .buttonStyle(.bordered)

                    Button(localized("測目錄")) {
                        let target = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
                        tocURL = target
                        selectedTab = .toc
                        Task { await engine.runTOC(url: target) }
                    }
                    .font(DSFont.caption.weight(.medium))
                    .buttonStyle(.bordered)
                }
            }
            if !book.bookUrl.isEmpty {
                Text(book.bookUrl)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private func detailPreviewRow(_ info: OnlineBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.name)
                        .font(DSFont.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.textPrimary)
                    Text(info.author.isEmpty ? localized("未知作者") : info.author)
                        .font(DSFont.caption)
                        .foregroundStyle(DSColor.textSecondary)
                }
                Spacer()
                Button(localized("測目錄")) {
                    let target = info.tocUrl.isEmpty ? info.bookUrl : info.tocUrl
                    tocURL = target
                    selectedTab = .toc
                    Task { await engine.runTOC(url: target) }
                }
                .font(DSFont.caption.weight(.medium))
                .buttonStyle(.borderedProminent)
            }
            if !info.intro.isEmpty {
                Text(info.intro)
                    .font(DSFont.caption)
                    .foregroundStyle(DSColor.textSecondary)
                    .lineLimit(3)
            }
        }
        .padding(.vertical, 2)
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
                Task { await engine.runContent(url: ch.url) }
            }
            .font(DSFont.caption.weight(.medium))
            .buttonStyle(.bordered)
        }
    }

    private func contentPreviewRow(_ content: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(content.prefix(320)))
                .font(DSFont.caption)
                .foregroundStyle(DSColor.textPrimary)
                .lineLimit(6)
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
        .padding(.vertical, 2)
    }

    private var logFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LogFilter.allCases) { filter in
                    let isSelected = logFilter == filter
                    Button {
                        logFilter = filter
                    } label: {
                        Text(localized(filter.rawValue))
                            .font(DSFont.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? DSColor.accent : DSColor.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(isSelected ? DSColor.accent.opacity(0.12) : Color(uiColor: .tertiarySystemFill))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Helpers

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
        if list.count > 6 { list = Array(list.prefix(6)) }
        recentKeywords = list
        UserDefaults.standard.set(list, forKey: Self.recentKeywordsKey)
    }
}

// MARK: - Log Row

private struct DebugLogRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let entry: DebugLogEntry
    var onExpandFullText: (() -> Void)? = nil
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if entry.detail != nil {
                Button {
                    withAnimation(reduceMotion ? nil : DSAnimation.fast) {
                        isExpanded.toggle()
                    }
                } label: {
                    header
                }
            } else {
                header
            }

            if isExpanded, let detail = entry.detail {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(DSColor.textSecondary)
                        .textSelection(.enabled)
                    if detail.count > 240, let onExpandFullText {
                        Button(localized("全螢幕查看")) {
                            onExpandFullText()
                        }
                        .font(DSFont.caption2.weight(.medium))
                    }
                }
                .padding(.leading, 28)
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .background(Color(.systemGray6))
                .cornerRadius(6)
            }

            if entry.detail != nil {
                HStack {
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(DSFont.caption2)
                        .foregroundStyle(DSColor.textSecondary)
                }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                UIPasteboard.general.string = entry.plainText
            } label: {
                Label(localized("複製"), systemImage: "doc.on.doc")
            }
            if let onExpandFullText, entry.detail != nil {
                Button {
                    onExpandFullText()
                } label: {
                    Label(localized("全螢幕查看"), systemImage: "arrow.up.left.and.arrow.down.right")
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(icon)
                .font(DSFont.body)
                .foregroundStyle(DSColor.textPrimary)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.step)
                    .font(DSFont.caption)
                    .foregroundColor(color.opacity(0.8))
                    .bold()

                Text(entry.summary)
                    .font(DSFont.subheadline)
                    .foregroundColor(color)
                    .lineLimit(isExpanded ? nil : 2)
            }

            Spacer()

            Text(entry.timestamp, style: .time)
                .font(DSFont.caption2)
                .foregroundStyle(DSColor.textSecondary)
        }
        .multilineTextAlignment(.leading)
    }

    private var icon: String {
        switch entry.level {
        case .info:     return "ℹ️"
        case .success:  return "✅"
        case .warning:  return "⚠️"
        case .error:    return "❌"
        case .pipeline: return "🔍"
        }
    }

    private var color: Color {
        switch entry.level {
        case .info:     return .primary
        case .success:  return .green
        case .warning:  return .orange
        case .error:    return .red
        case .pipeline: return .secondary
        }
    }
}
