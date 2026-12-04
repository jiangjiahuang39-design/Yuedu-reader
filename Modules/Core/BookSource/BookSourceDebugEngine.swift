import Foundation
import Combine

// MARK: - Log & Network Models

enum DebugLevel: String {
    case info     = "info"
    case success  = "success"
    case warning  = "warning"
    case error    = "error"
    case pipeline = "pipeline"
}

struct DebugLogEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let level: DebugLevel
    let step: String
    let summary: String
    var detail: String?

    init(level: DebugLevel, step: String, summary: String, detail: String? = nil) {
        self.timestamp = Date()
        self.level = level
        self.step = step
        self.summary = summary
        self.detail = detail
    }
}

extension DebugLogEntry {
    var plainText: String {
        let time = timestamp.formatted(.verbatim(
            "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
            timeZone: .current,
            calendar: .current
        ))
        var lines = ["\(time) [\(level.rawValue)] \(step)", summary]
        if let detail, !detail.isEmpty {
            lines.append(detail)
        }
        return lines.joined(separator: "\n")
    }

    static func plainText(of entries: [DebugLogEntry]) -> String {
        entries.map(\.plainText).joined(separator: "\n\n")
    }
}

struct DebugNetworkTrace: Sendable, Identifiable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let url: String
    let requestHeaders: [String: String]
    let requestBody: String
    let statusCode: Int?
    let responseHeaders: [String: String]
    let responseBody: String
}

struct DebugProcessStep: Identifiable {
    let id = UUID()
    let timestamp: Date
    let title: String
    let rule: String
    let result: String
    let isError: Bool
    let isWarning: Bool

    var formattedText: String {
        let time = timestamp.formatted(.verbatim(
            "\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
            timeZone: .current,
            calendar: .current
        ))
        var lines = ["[\(time)] \(title)"]
        if !rule.isEmpty { lines.append("⎡ \(rule)") }
        if !result.isEmpty { lines.append("⎣ \(result)") }
        return lines.joined(separator: "\n")
    }
}

enum DebugStageKey: String, CaseIterable, Identifiable {
    case search
    case explore
    case detail
    case toc
    case content
    case fullPipeline

    var id: String { rawValue }
}

struct DebugStageBadge: Identifiable, Equatable {
    enum Status: Equatable {
        case running
        case success
        case warning
        case error
    }

    let id = UUID()
    let title: String
    let durationText: String
    let status: Status
}

struct DebugStageSnapshot {
    var logs: [DebugLogEntry] = []
    var badges: [DebugStageBadge] = []
    var totalDurationSeconds: TimeInterval? = nil
    var processSteps: [DebugProcessStep] = []
    var networkTraces: [DebugNetworkTrace] = []
    var books: [OnlineBook] = []
    var bookInfo: OnlineBook? = nil
    var chapters: [OnlineChapterRef] = []
    var contentText: String? = nil
    var totalCount: Int? = nil
    var errorMessage: String? = nil
}

// MARK: - Engine

@MainActor
final class BookSourceDebugEngine: ObservableObject {

    @Published var logs: [DebugLogEntry] = []
    @Published var isRunning = false
    @Published private(set) var source: BookSource
    @Published var snapshots: [DebugStageKey: DebugStageSnapshot] = [:]
    @Published var exploreCategories: [ModernParserBridge.DiscoverItem] = []
    @Published var isLoadingExploreCategories = false
    @Published var exploreCategoriesError: String? = nil

    private var host: SourceScriptHost<ModernParserBridge>
    private let requestSession: URLSession
    private var activeStage: DebugStageKey = .search

    init(source: BookSource, requestSession: URLSession = LegadoJSBridge.requestSession) {
        self.source = source
        self.requestSession = requestSession
        self.host = SourceScriptHost(bridgeFor: source, requestSession: requestSession)
    }

    func updateSource(_ newSource: BookSource) {
        self.source = newSource
        self.host = SourceScriptHost(bridgeFor: newSource, requestSession: requestSession)
        self.exploreCategories = []
        self.exploreCategoriesError = nil
    }

    func selectStage(_ stage: DebugStageKey) {
        activeStage = stage
        logs = snapshots[stage]?.logs ?? []
    }

    func snapshot(for stage: DebugStageKey) -> DebugStageSnapshot {
        snapshots[stage] ?? DebugStageSnapshot()
    }

    func loadExploreCategoriesIfNeeded(force: Bool = false) async {
        guard force || (exploreCategories.isEmpty && !isLoadingExploreCategories) else { return }
        let trimmed = source.exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            exploreCategories = []
            exploreCategoriesError = nil
            return
        }
        isLoadingExploreCategories = true
        exploreCategoriesError = nil
        do {
            let items = try await host.getExploreItems(page: 1, variableOverlay: [:])
            exploreCategories = items.filter {
                !($0.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        } catch {
            exploreCategoriesError = error.localizedDescription
        }
        isLoadingExploreCategories = false
    }

    // MARK: - Public Run Methods

    func runSearch(keyword: String, page: Int = 1) async {
        activeStage = .search
        guard !keyword.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog(.warning, step: "搜索", summary: "關鍵字不能為空")
            return
        }
        resetStage(.search)
        await observing(stage: "搜索", key: .search, singleItemOnly: true) {
            appendLog(.info, step: "搜索", summary: "關鍵字: \(keyword)，頁碼: \(page)")
            appendLog(.info, step: "搜索 URL", summary: source.searchUrl)

            let t0 = Date()
            do {
                let books = try await host.searchBooks(keyword: keyword, page: page)
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.search] ?? DebugStageSnapshot()
                snap.books = books
                snap.totalCount = books.count
                snap.totalDurationSeconds = duration
                if books.isEmpty {
                    snap.badges = [DebugStageBadge(title: "搜索", durationText: elapsed, status: .warning)]
                    snapshots[.search] = snap
                    appendLog(.warning, step: "搜索結果", summary: "無結果（\(elapsed)）")
                } else {
                    snap.badges = [DebugStageBadge(title: "搜索 \(books.count)本", durationText: elapsed, status: .success)]
                    snapshots[.search] = snap
                    appendLog(.success, step: "搜索結果",
                              summary: "共 \(books.count) 本書（\(elapsed)）",
                              detail: books.prefix(3).map {
                                  "📖 \($0.name) — \($0.author)\n    詳情URL: \($0.bookUrl)"
                              }.joined(separator: "\n"))
                }
            } catch {
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.search] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                snap.badges = [DebugStageBadge(title: "搜索", durationText: elapsed, status: .error)]
                snapshots[.search] = snap
                appendLog(.error, step: "搜索失敗", summary: error.localizedDescription)
            }
        }
    }

    func runExplore(ruleUrl: String, title: String = "", page: Int = 1) async {
        activeStage = .explore
        let trimmed = ruleUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            appendLog(.warning, step: "發現", summary: "發現 URL 不能為空")
            return
        }
        resetStage(.explore)
        await observing(stage: "發現", key: .explore, singleItemOnly: true) {
            let label = title.isEmpty ? trimmed : "\(title) (\(trimmed))"
            appendLog(.info, step: "發現", summary: "入口: \(label)，頁碼: \(page)")

            let t0 = Date()
            do {
                let books = try await host.exploreBooks(ruleUrl: trimmed, page: page)
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.explore] ?? DebugStageSnapshot()
                snap.books = books
                snap.totalCount = books.count
                snap.totalDurationSeconds = duration
                if books.isEmpty {
                    snap.badges = [DebugStageBadge(title: "發現", durationText: elapsed, status: .warning)]
                    snapshots[.explore] = snap
                    appendLog(.warning, step: "發現結果", summary: "無結果（\(elapsed)）")
                } else {
                    snap.badges = [DebugStageBadge(title: "發現 \(books.count)本", durationText: elapsed, status: .success)]
                    snapshots[.explore] = snap
                    appendLog(.success, step: "發現結果",
                              summary: "共 \(books.count) 本書（\(elapsed)）",
                              detail: books.prefix(3).map {
                                  "📖 \($0.name) — \($0.author)\n    詳情URL: \($0.bookUrl)"
                              }.joined(separator: "\n"))
                }
            } catch {
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.explore] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                snap.badges = [DebugStageBadge(title: "發現", durationText: elapsed, status: .error)]
                snapshots[.explore] = snap
                appendLog(.error, step: "發現失敗", summary: error.localizedDescription)
            }
        }
    }

    func runBookInfo(url: String) async {
        activeStage = .detail
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog(.warning, step: "詳情", summary: "URL 不能為空"); return
        }
        resetStage(.detail)
        await observing(stage: "詳情", key: .detail, singleItemOnly: false) {
            appendLog(.info, step: "詳情", summary: "URL: \(url)")

            let t0 = Date()
            do {
                let book = try await host.getBookInfo(url: url)
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.detail] ?? DebugStageSnapshot()
                snap.bookInfo = book
                snap.totalDurationSeconds = duration
                snap.badges = [DebugStageBadge(title: "詳情", durationText: elapsed, status: .success)]
                snapshots[.detail] = snap
                appendLog(.success, step: "書籍詳情", summary: "《\(book.name)》（\(elapsed)）",
                          detail: """
                          書名: \(book.name)
                          作者: \(book.author)
                          封面: \(book.coverUrl)
                          簡介: \(book.intro.prefix(200))
                          目錄URL: \(book.tocUrl)
                          """)
            } catch {
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.detail] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                snap.badges = [DebugStageBadge(title: "詳情", durationText: elapsed, status: .error)]
                snapshots[.detail] = snap
                appendLog(.error, step: "詳情失敗", summary: error.localizedDescription)
            }
        }
    }

    func runTOC(url: String) async {
        activeStage = .toc
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog(.warning, step: "目錄", summary: "URL 不能為空"); return
        }
        resetStage(.toc)
        await observing(stage: "目錄", key: .toc, singleItemOnly: true) {
            appendLog(.info, step: "目錄", summary: "URL: \(url)")

            let t0 = Date()
            do {
                let chapters = try await host.getChapterList(url: url)
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.toc] ?? DebugStageSnapshot()
                snap.chapters = chapters
                snap.totalCount = chapters.count
                snap.totalDurationSeconds = duration
                if chapters.isEmpty {
                    snap.badges = [DebugStageBadge(title: "目錄", durationText: elapsed, status: .warning)]
                    snapshots[.toc] = snap
                    appendLog(.warning, step: "目錄結果", summary: "無章節（\(elapsed)）")
                } else {
                    snap.badges = [DebugStageBadge(title: "目錄 \(chapters.count)章", durationText: elapsed, status: .success)]
                    snapshots[.toc] = snap
                    appendLog(.success, step: "目錄結果", summary: "共 \(chapters.count) 章（\(elapsed)）")
                }
            } catch {
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.toc] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                snap.badges = [DebugStageBadge(title: "目錄", durationText: elapsed, status: .error)]
                snapshots[.toc] = snap
                appendLog(.error, step: "目錄失敗", summary: error.localizedDescription)
            }
        }
    }

    func runContent(url: String) async {
        activeStage = .content
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog(.warning, step: "正文", summary: "URL 不能為空"); return
        }
        resetStage(.content)
        await observing(stage: "正文", key: .content, singleItemOnly: false) {
            appendLog(.info, step: "正文", summary: "URL: \(url)")

            let t0 = Date()
            do {
                let content = try await host.getContent(url: url)
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.content] ?? DebugStageSnapshot()
                snap.contentText = content
                snap.totalDurationSeconds = duration
                if content.isEmpty {
                    snap.badges = [DebugStageBadge(title: "正文", durationText: elapsed, status: .warning)]
                    snapshots[.content] = snap
                    appendLog(.warning, step: "正文結果", summary: "空內容（\(elapsed)）")
                } else {
                    snap.badges = [DebugStageBadge(title: "正文 \(content.count)字", durationText: elapsed, status: .success)]
                    snapshots[.content] = snap
                    appendLog(.success, step: "正文結果",
                              summary: "\(content.count) 字符（\(elapsed)）",
                              detail: content)
                }
            } catch {
                let duration = Date().timeIntervalSince(t0)
                let elapsed = String(format: "%.2fs", duration)
                var snap = snapshots[.content] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                snap.badges = [DebugStageBadge(title: "正文", durationText: elapsed, status: .error)]
                snapshots[.content] = snap
                appendLog(.error, step: "正文失敗", summary: error.localizedDescription)
            }
        }
    }

    func runFullPipeline(keyword: String) async {
        activeStage = .fullPipeline
        guard !keyword.trimmingCharacters(in: .whitespaces).isEmpty else {
            appendLog(.warning, step: "全流程", summary: "關鍵字不能為空")
            return
        }
        resetStage(.fullPipeline)
        await observing(stage: "流程", key: .fullPipeline, singleItemOnly: true) {
            let t0 = Date()
            var badges: [DebugStageBadge] = []
            appendLog(.info, step: "搜索", summary: "關鍵字: \(keyword)，頁碼: 1")
            do {
                let tSearch = Date()
                let books = try await host.searchBooks(keyword: keyword, page: 1)
                let searchElapsed = String(format: "%.2fs", Date().timeIntervalSince(tSearch))
                if books.isEmpty {
                    badges.append(DebugStageBadge(title: "搜索", durationText: searchElapsed, status: .warning))
                    updateBadges(badges, for: .fullPipeline)
                    appendLog(.warning, step: "搜索結果", summary: "無結果，流程中止")
                    return
                }
                badges.append(DebugStageBadge(title: "搜索", durationText: searchElapsed, status: .success))
                updateBadges(badges, for: .fullPipeline)
                appendLog(.success, step: "搜索結果", summary: "共 \(books.count) 本書，取第一本")
                let book = books[0]
                appendLog(.pipeline, step: "流程", summary: "→ 詳情頁: \(book.bookUrl)")

                let tDetail = Date()
                let info = try await host.getBookInfo(url: book.bookUrl)
                let detailElapsed = String(format: "%.2fs", Date().timeIntervalSince(tDetail))
                badges.append(DebugStageBadge(title: "詳情", durationText: detailElapsed, status: .success))
                var snap = snapshots[.fullPipeline] ?? DebugStageSnapshot()
                snap.books = books
                snap.bookInfo = info
                snap.badges = badges
                snapshots[.fullPipeline] = snap

                appendLog(.success, step: "書籍詳情", summary: "《\(info.name)》 \(info.author)")
                appendLog(.pipeline, step: "流程", summary: "→ 目錄頁: \(info.tocUrl)")

                let tToc = Date()
                let chapters = try await host.getChapterList(url: info.tocUrl)
                let tocElapsed = String(format: "%.2fs", Date().timeIntervalSince(tToc))
                if chapters.isEmpty {
                    badges.append(DebugStageBadge(title: "目錄", durationText: tocElapsed, status: .warning))
                    updateBadges(badges, for: .fullPipeline)
                    appendLog(.warning, step: "目錄結果", summary: "無章節，流程中止")
                    return
                }
                badges.append(DebugStageBadge(title: "目錄", durationText: tocElapsed, status: .success))
                snap = snapshots[.fullPipeline] ?? DebugStageSnapshot()
                snap.chapters = chapters
                snap.badges = badges
                snapshots[.fullPipeline] = snap

                appendLog(.success, step: "目錄結果", summary: "共 \(chapters.count) 章，取第一章")
                let first = chapters[0]
                appendLog(.pipeline, step: "流程", summary: "→ 正文: \(first.title)")

                let tContent = Date()
                let content = try await host.getContent(url: first.url)
                let contentElapsed = String(format: "%.2fs", Date().timeIntervalSince(tContent))
                if content.isEmpty {
                    badges.append(DebugStageBadge(title: "正文", durationText: contentElapsed, status: .warning))
                    updateBadges(badges, for: .fullPipeline)
                    appendLog(.warning, step: "正文結果", summary: "空內容，流程中止")
                } else {
                    badges.append(DebugStageBadge(title: "正文", durationText: contentElapsed, status: .success))
                    snap = snapshots[.fullPipeline] ?? DebugStageSnapshot()
                    snap.contentText = content
                    snap.badges = badges
                    snap.totalDurationSeconds = Date().timeIntervalSince(t0)
                    snapshots[.fullPipeline] = snap
                    appendLog(.success, step: "正文結果",
                              summary: "\(content.count) 字符",
                              detail: content)
                }
                let elapsed = String(format: "%.2fs", Date().timeIntervalSince(t0))
                appendLog(.success, step: "全流程", summary: "完成（\(elapsed)）")
            } catch {
                let duration = Date().timeIntervalSince(t0)
                var snap = snapshots[.fullPipeline] ?? DebugStageSnapshot()
                snap.totalDurationSeconds = duration
                snap.errorMessage = error.localizedDescription
                badges.append(DebugStageBadge(title: "失敗", durationText: "", status: .error))
                snap.badges = badges
                snapshots[.fullPipeline] = snap
                appendLog(.error, step: "全流程失敗", summary: error.localizedDescription)
            }
        }
    }

    func clear() {
        logs.removeAll()
        snapshots[activeStage] = DebugStageSnapshot()
    }

    func clear(stage: DebugStageKey) {
        snapshots[stage] = DebugStageSnapshot()
        if activeStage == stage {
            logs.removeAll()
        }
    }

    @discardableResult
    func exportLogsAsText() -> URL {
        let lines = logs.map { entry -> String in
            var line = "\(entry.step): \(entry.summary)"
            if let detail = entry.detail {
                line += "\n" + detail.split(separator: "\n").map { "  \($0)" }.joined(separator: "\n")
            }
            return line
        }.joined(separator: "\n")

        let ts = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let filename = "yuedu_pipeline_\(ts).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? lines.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Private

    private func resetStage(_ stage: DebugStageKey) {
        logs.removeAll()
        snapshots[stage] = DebugStageSnapshot()
    }

    private func updateBadges(_ badges: [DebugStageBadge], for stage: DebugStageKey) {
        var snap = snapshots[stage] ?? DebugStageSnapshot()
        snap.badges = badges
        snapshots[stage] = snap
    }

    private func observing(stage: String, key: DebugStageKey, singleItemOnly: Bool, _ body: () async -> Void) async {
        isRunning = true
        let tracker = SingleItemProcessTracker(stage: stage, singleItemOnly: singleItemOnly)
        await host.setDebugObserver { [weak self] event in
            let processed = tracker.consume(event)
            let legacyEntry = Self.debugEntry(for: event, stage: stage)
            Task { @MainActor [weak self] in
                guard let self else { return }
                var snap = self.snapshots[key] ?? DebugStageSnapshot()
                if !processed.skipLegacy {
                    snap.logs.append(legacyEntry)
                    if self.activeStage == key {
                        self.logs.append(legacyEntry)
                    }
                }
                if let step = processed.step {
                    snap.processSteps.append(step)
                }
                self.snapshots[key] = snap
            }
        }
        await host.setNetworkObserver { [weak self] trace in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var snap = self.snapshots[key] ?? DebugStageSnapshot()
                snap.networkTraces.append(trace)
                self.snapshots[key] = snap
            }
        }
        await body()
        await host.setDebugObserver(nil)
        await host.setNetworkObserver(nil)
        isRunning = false
    }

    private func appendLog(_ level: DebugLevel, step: String, summary: String, detail: String? = nil) {
        let entry = DebugLogEntry(level: level, step: step, summary: summary, detail: detail)
        var snap = snapshots[activeStage] ?? DebugStageSnapshot()
        snap.logs.append(entry)
        snapshots[activeStage] = snap
        logs.append(entry)
    }

    private nonisolated static func debugEntry(for event: RuleDebugEvent, stage: String) -> DebugLogEntry {
        let log = event.legadoStyleLog
        let level: DebugLevel
        let step: String
        let summary: String
        var detail: String?

        switch event {
        case .contentSet(let type, let length, let preview, _):
            level = .info
            step = "[\(stage)] 原始數據"
            summary = "類型: \(type)  長度: \(length)字符"
            detail = preview.isEmpty ? nil : preview
        case .rulesParsed(let ruleStr, let segments):
            level = .pipeline
            step = "[\(stage)] 規則解析"
            summary = "規則: \(String(ruleStr.prefix(60)))"
            detail = segments.map { s in
                "  [\(s.index)] mode=\(s.mode)  rule=\(String(s.rule.prefix(60)))"
                + (s.replacePattern.isEmpty ? "" : "  ##\(s.replacePattern)")
            }.joined(separator: "\n")
        case .beforeExtract(let idx, let mode, let qualifiedRule, _):
            level = .pipeline
            step = "[\(stage)] 提取 #\(idx)"
            summary = "[\(mode)] \(String(qualifiedRule.prefix(80)))"
            detail = nil
        case .afterExtractValue(let idx, let result):
            level = result.isEmpty ? .warning : .pipeline
            step = "[\(stage)] 提取結果 #\(idx)"
            summary = result.isEmpty ? "（空）" : String(result.prefix(120))
            detail = result.count > 120 ? result : nil
        case .afterExtractList(let idx, let count, let items):
            level = count == 0 ? .warning : .pipeline
            step = "[\(stage)] 提取列表 #\(idx)"
            summary = "共 \(count) 項"
            detail = items.enumerated().map { "  [\($0)] \($1)" }.joined(separator: "\n")
        case .regexApplied(let idx, let pattern, let replacement, let before, let after):
            level = .pipeline
            step = "[\(stage)] 正則替換 #\(idx)"
            summary = "##\(String(pattern.prefix(40)))##\(String(replacement.prefix(20)))"
            detail = "前: \(String(before.prefix(100)))\n後: \(String(after.prefix(100)))"
        case .jsExecuted(let idx, _, _, let result):
            level = .pipeline
            step = "[\(stage)] JS執行 #\(idx)"
            summary = result.isEmpty ? "（空結果）" : String(result.prefix(120))
            detail = log
        case .extractionError(let idx, let mode, _, let error):
            level = .error
            step = "[\(stage)] 提取錯誤 #\(idx)"
            summary = "[\(mode)] \(error)"
            detail = nil
        case .finalResult(let value, let ms):
            level = value.isEmpty ? .warning : .success
            step = "[\(stage)] 最終值"
            summary = (value.isEmpty ? "（空）" : String(value.prefix(120)))
                + String(format: "  (%.1fms)", ms)
            detail = value.count > 120 ? value : nil
        case .finalResultList(let values, let ms):
            level = values.isEmpty ? .warning : .success
            step = "[\(stage)] 最終列表"
            summary = "共 \(values.count) 項" + String(format: "  (%.1fms)", ms)
            detail = values.prefix(20).enumerated().map { "  [\($0)] \($1)" }.joined(separator: "\n")
        }

        return DebugLogEntry(level: level, step: step, summary: summary, detail: detail)
    }
}

/// Filters per-item `RuleDebugEvent`s so multi-item stages (search/explore/TOC) only record
/// the list split + the 1st item's field extraction trace in `⎡ / ⎣` format.
private final class SingleItemProcessTracker: @unchecked Sendable {
    private let stage: String
    private let singleItemOnly: Bool
    private let lock = NSLock()
    private var sawListSplit = false
    private var itemContentCount = 0
    private var lastRule: String = ""

    init(stage: String, singleItemOnly: Bool) {
        self.stage = stage
        self.singleItemOnly = singleItemOnly
    }

    func consume(_ event: RuleDebugEvent) -> (step: DebugProcessStep?, skipLegacy: Bool) {
        lock.lock()
        defer { lock.unlock() }

        if singleItemOnly && sawListSplit {
            if case .contentSet = event {
                itemContentCount += 1
            }
            if itemContentCount >= 2 {
                return (nil, true)
            }
        }

        switch event {
        case .contentSet(let type, let length, let preview, _):
            let title = sawListSplit ? "第 1 項原始切片（\(type)，\(length) 字符）" : "執行分割／載入原始數據（\(type)，\(length) 字符）"
            return (DebugProcessStep(
                timestamp: Date(),
                title: title,
                rule: "",
                result: String(preview.prefix(300)),
                isError: false,
                isWarning: false
            ), false)

        case .rulesParsed(let ruleStr, _):
            lastRule = ruleStr
            return (nil, false)

        case .beforeExtract(_, let mode, let qualifiedRule, _):
            lastRule = "[\(mode)] \(qualifiedRule)"
            return (nil, false)

        case .afterExtractList(_, _, _):
            return (nil, false)

        case .finalResultList(let values, let ms):
            sawListSplit = true
            let suffix = singleItemOnly ? "（以下僅展示第 1 項解析過程）" : ""
            return (DebugProcessStep(
                timestamp: Date(),
                title: String(format: "執行分割規則 (%.1fms)", ms),
                rule: lastRule,
                result: "共 \(values.count) 項\(suffix)",
                isError: false,
                isWarning: values.isEmpty
            ), false)

        case .finalResult(let value, let ms):
            let display = value.isEmpty ? "（空）" : value
            return (DebugProcessStep(
                timestamp: Date(),
                title: String(format: "執行規則 (%.1fms)", ms),
                rule: lastRule,
                result: display,
                isError: false,
                isWarning: value.isEmpty
            ), false)

        case .extractionError(_, let mode, _, let error):
            return (DebugProcessStep(
                timestamp: Date(),
                title: "提取錯誤",
                rule: lastRule.isEmpty ? "[\(mode)]" : lastRule,
                result: error,
                isError: true,
                isWarning: false
            ), false)

        default:
            return (nil, false)
        }
    }
}
