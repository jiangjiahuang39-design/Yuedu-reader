import YueduCoreText
import Foundation
import SwiftSoup

/// EPUB semantic ingestion, before either CSS frontend. Resource bytes and
/// import/font processing remain owned by BookResourceProvider/EPUBStyleResolver.
enum EPUBStylesheetIngestion {
    @MainActor
    static func collect(
        html: String, chapterHref: String,
        resourceProvider: any BookResourceProvider, styleResolver: EPUBStyleResolver
    ) async -> CSSFrontendInput {
        let coordinator = styleResolver.offMainCoordinator
        let collected = await Task.detached(priority: .userInitiated) {
            await collectOffMain(
                html: html,
                chapterHref: chapterHref,
                resourceProvider: resourceProvider,
                coordinator: coordinator
            )
        }.value
        for outcome in collected.outcomes {
            if styleResolver.cachedProcessedStylesheet(forCacheKey: outcome.cacheKey) == nil {
                styleResolver.commitProcessedStylesheet(outcome)
            }
        }
        return collected.input
    }

    private nonisolated static func collectOffMain(
        html: String,
        chapterHref: String,
        resourceProvider: any BookResourceProvider,
        coordinator: EPUBStyleResolver.StylesheetOffMainCoordinator
    ) async -> (input: CSSFrontendInput, outcomes: [EPUBStyleResolver.OffMainStylesheetOutcome]) {
        let collectStarted = ProcessInfo.processInfo.systemUptime
        var sheets: [AuthorStylesheet] = []
        var diagnostics: [CSSFrontendDiagnostic] = []
        var collectedOutcomes: [EPUBStyleResolver.OffMainStylesheetOutcome] = []
        var outcomeByCacheKey: [String: EPUBStyleResolver.OffMainStylesheetOutcome] = [:]
        // Share publication-resource bytes between linked stylesheets and nested @import
        // processing for this one collection only. This avoids retaining whole-book resources.
        let resourceDataCache = EPUBCSSResourceDataCache()
        func processOffMain(
            _ cssText: String,
            cssHref: String,
            cacheIdentity: String? = nil
        ) async -> EPUBStyleResolver.ProcessedStylesheet {
            let key = cacheIdentity.map { "authored:\($0)" }
                ?? (cssHref.isEmpty ? "inline:\(chapterHref)" : cssHref)
            if let existing = outcomeByCacheKey[key] {
                return existing.result
            }
            let outcome = await coordinator.process(
                cssText,
                cssHref: cssHref,
                chapterHref: chapterHref,
                cacheIdentity: cacheIdentity,
                resourceProvider: resourceProvider,
                resourceDataCache: resourceDataCache
            )
            outcomeByCacheKey[key] = outcome
            collectedOutcomes.append(outcome)
            return outcome.result
        }
        var htmlParseMs = 0
        var htmlNodeCount = 0
        var linkedHrefCount = 0
        func report(_ message: String, order: Int, label: String) {
            diagnostics.append(CSSFrontendDiagnostic(
                stage: .ingestion, stylesheet: StylesheetIdentity(sourceOrder: order, label: label),
                semanticPath: nil, property: nil, message: message
            ))
        }
        do {
            let parseStarted = ProcessInfo.processInfo.systemUptime
            let document = try SwiftSoup.parse(html)
            let head = document.head()
            let nodes = try head?.select("link, style").array() ?? []
            htmlNodeCount = nodes.count
            htmlParseMs = Int(((ProcessInfo.processInfo.systemUptime - parseStarted) * 1000).rounded())
            var linkedHrefs = resourceProvider.cssResourceHrefs()
            for link in try head?.select("link[rel=stylesheet]").array() ?? [] {
                let href = try link.attr("href")
                guard !href.isEmpty else { continue }
                let resolved = EPUBStyleResolver.resolveCSSHref(href, cssHref: "", chapterHref: chapterHref)
                if !linkedHrefs.contains(resolved) { linkedHrefs.append(resolved) }
            }
            linkedHrefCount = linkedHrefs.count

            // Reuse already-processed book-wide linked stylesheets across chapters of the same book
            // before touching the publication archive, avoiding redundant ZIP reads and regex transforms.
            var linkedResults: [String: EPUBStyleResolver.ProcessedStylesheet] = [:]
            var uncachedLinkedHrefs: [String] = []
            for href in linkedHrefs {
                if let cachedOutcome = await coordinator.cachedOutcome(forCacheKey: href) {
                    linkedResults[href] = cachedOutcome.result
                    if outcomeByCacheKey[href] == nil {
                        outcomeByCacheKey[href] = cachedOutcome
                        collectedOutcomes.append(cachedOutcome)
                    }
                } else {
                    uncachedLinkedHrefs.append(href)
                }
            }

            // Read only uncached linked stylesheet resources concurrently before processing them.
            // A linked sheet may also be imported by another sheet (for example fonts.css
            // imported by main.css); the collection-scoped resource cache coalesces those
            // reads. Processing and inlining remain sequential below, preserving source and
            // @import cascade order exactly as before.
            let linkedPrefetchStarted = ProcessInfo.processInfo.systemUptime
            if !uncachedLinkedHrefs.isEmpty {
                let resourceURLs = uncachedLinkedHrefs.map { resourceProvider.resourceURL(for: $0) }
                await withTaskGroup(of: Void.self) { group in
                    var nextIndex = 0
                    let workerCount = min(4, resourceURLs.count)
                    for _ in 0..<workerCount {
                        let url = resourceURLs[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            _ = try? await resourceDataCache.read(url, using: resourceProvider)
                        }
                    }
                    while await group.next() != nil {
                        guard nextIndex < resourceURLs.count else { continue }
                        let url = resourceURLs[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            _ = try? await resourceDataCache.read(url, using: resourceProvider)
                        }
                    }
                }
            }
            let linkedPrefetchMs = Int(((ProcessInfo.processInfo.systemUptime - linkedPrefetchStarted) * 1000).rounded())
            AppLogger.parse("reader.css.linkedPrefetch count=\(linkedHrefCount) uncached=\(uncachedLinkedHrefs.count) concurrency=4 elapsedMs=\(linkedPrefetchMs)")

            // Capture the exact old processedCSS array before authored-node
            // processing. Remove this replay only after Current is retired.
            func appendCompatibility(_ text: String, source: AuthorStylesheet.Source) {
                guard !text.isEmpty else { return }
                sheets.append(AuthorStylesheet(
                    source: source, text: text, sourceOrder: sheets.count,
                    currentCompatibilityOrder: sheets.count, currentCompatibilityOnly: true,
                    media: nil, isAlternate: false
                ))
            }
            for (ordinal, node) in nodes.enumerated() where node.tagName() == "style" {
                let raw = try node.html()
                guard !raw.isEmpty else { continue }
                let label = "\(chapterHref)#style[\(ordinal)]"
                let processStarted = ProcessInfo.processInfo.systemUptime
                let processed = await processOffMain(raw, cssHref: "", cacheIdentity: label).text
                let processMs = Int(((ProcessInfo.processInfo.systemUptime - processStarted) * 1000).rounded())
                AppLogger.parse("reader.css.inline source=\(label) chars=\(raw.utf16.count) processMs=\(processMs)")
                appendCompatibility(processed, source: .inline(nodeOrdinal: ordinal))
            }
            // Per-collection memo avoids reading a linked resource twice for
            // the two order projections; the adapter owns the chapter cache.
            var loadFailures: [String: String] = [:]
            func load(_ href: String) async -> EPUBStyleResolver.ProcessedStylesheet? {
                if let result = linkedResults[href] { return result }
                if loadFailures[href] != nil { return nil }
                do {
                    let readStarted = ProcessInfo.processInfo.systemUptime
                    let resourceURL = resourceProvider.resourceURL(for: href)
                    let readResult = try await resourceDataCache.read(resourceURL, using: resourceProvider)
                    let data = readResult.data
                    let readMs = Int(((ProcessInfo.processInfo.systemUptime - readStarted) * 1000).rounded())
                    let decodeStarted = ProcessInfo.processInfo.systemUptime
                    guard let raw = String(data: data, encoding: .utf8) else {
                        throw CocoaError(.fileReadInapplicableStringEncoding)
                    }
                    let decodeMs = Int(((ProcessInfo.processInfo.systemUptime - decodeStarted) * 1000).rounded())
                    let processStarted = ProcessInfo.processInfo.systemUptime
                    let result = await processOffMain(raw, cssHref: href)
                    let processMs = Int(((ProcessInfo.processInfo.systemUptime - processStarted) * 1000).rounded())
                    AppLogger.parse("reader.css.linked href=\(href) bytes=\(data.count) resourcePath=\(readResult.path) readMs=\(readMs) decodeMs=\(decodeMs) processMs=\(processMs)")
                    linkedResults[href] = result
                    return result
                } catch {
                    let message = "stylesheet load failed: \(href): \(error)"
                    loadFailures[href] = message
                    AppLogger.parse("[EPUBStylesheetIngestion] \(message)")
                    return nil
                }
            }
            for href in linkedHrefs {
                if let result = await load(href) {
                    appendCompatibility(result.text, source: .linked(href: href))
                }
            }

            for (ordinal, node) in nodes.enumerated() {
                let source: AuthorStylesheet.Source
                let result: EPUBStyleResolver.ProcessedStylesheet?
                let label: String
                var alternate = false
                if node.tagName() == "style" {
                    source = .inline(nodeOrdinal: ordinal)
                    label = "\(chapterHref)#style[\(ordinal)]"
                    result = await processOffMain(
                        try node.html(), cssHref: "", cacheIdentity: label
                    )
                } else {
                    let rel = try node.attr("rel").lowercased().split(whereSeparator: { $0.isWhitespace })
                    guard rel.contains("stylesheet") else { continue }
                    alternate = rel.contains("alternate")
                    let href = try node.attr("href")
                    guard !href.isEmpty else {
                        report("stylesheet load failed: empty href", order: ordinal, label: chapterHref)
                        continue
                    }
                    label = EPUBStyleResolver.resolveCSSHref(href, cssHref: "", chapterHref: chapterHref)
                    source = .linked(href: label)
                    result = await load(label)
                    if let failure = loadFailures[label] { report(failure, order: ordinal, label: label) }
                }
                let media = try node.hasAttr("media") ? node.attr("media") : nil
                let sheet = AuthorStylesheet(
                    source: source, text: result?.text ?? "", sourceOrder: ordinal,
                    currentCompatibilityOrder: nil, currentCompatibilityOnly: false,
                    media: media, isAlternate: alternate, loadFailed: result == nil
                )
                sheets.append(sheet)
                if !sheet.hasSupportedMedia { report("unsupported media: \(media ?? "")", order: ordinal, label: label) }
                if alternate { report("inactive alternate stylesheet", order: ordinal, label: label) }
                for message in result?.diagnostics ?? [] { report(message, order: ordinal, label: label) }
            }
        } catch {
            AppLogger.parse("[EPUBStylesheetIngestion] HTML collection failed: \(error)")
            report("HTML collection failed: \(error)", order: 0, label: chapterHref)
        }
        let totalMs = Int(((ProcessInfo.processInfo.systemUptime - collectStarted) * 1000).rounded())
        let htmlBytes = html.utf8.count
        AppLogger.parse("reader.css.collect chapter=\(chapterHref) htmlBytes=\(htmlBytes) htmlNodes=\(htmlNodeCount) linked=\(linkedHrefCount) stylesheetEntries=\(sheets.count) parseMs=\(htmlParseMs) totalMs=\(totalMs)")
        return (CSSFrontendInput(html: html, stylesheets: sheets, diagnostics: diagnostics), collectedOutcomes)
    }
}
