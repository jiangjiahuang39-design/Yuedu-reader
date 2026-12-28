import Foundation
import SwiftSoup

/// Exact-match cache for parsed SwiftSoup documents, confined to one serial owner.
///
/// The rule engine hands every extraction the raw HTML STRING, and each
/// extractor called `SwiftSoup.parse` again — so a book-info parse with ten
/// CSS field rules rebuilt the same page DOM ten times, and every TOC page
/// built it once for `chapterList` and once more for `nextTocUrl`. This cache
/// makes repeated extractions over the same page string reuse one DOM.
///
/// Only "page-sized" content (≥ `minimumCacheableLength`) is cached: per-item
/// fragments (a chapter row's outerHtml) are small, cheap to parse, and would
/// otherwise flush the page entry out.
///
/// # Why per-thread, and never shared
///
/// SwiftSoup **mutates node state during reads**. `Attributes.getIgnoreCase` and
/// `hasKeyIgnoreCase` lazily populate `Attributes.lowercasedKeysCache`, and
/// `Element.select` fills `Element.selectorResultCache` /
/// `selectorResultCacheRoot`. Two threads merely *querying* the same `Document`
/// are therefore two threads writing the same stored properties.
///
/// This was a global singleton whose lock covered the entry list but not the
/// `Document` it handed out, on the reasoning that same-source parses are
/// serialized by `BookSourceSession` and different sources use different page
/// strings. Neither holds: the session handed out the bridge *without* the parse
/// lock by design, and even with every bridge call now on the source's host, a
/// JS-side `LegadoJsoupBridge.parse` runs on the engine's JS queue, a different
/// thread from an extractor on the host; and nothing prevents two flows from
/// parsing byte-identical HTML. It
/// produced shipped crashes: `EXC_BAD_ACCESS` in `Attributes.getIgnoreCaseSlice`,
/// `Attributes.updateLowercasedKeysCache` and `Element.storeSelectorResult`, with
/// a double `doDecrementSlow` above them — concurrent release of one object.
///
/// `current` is only for synchronous extractors: a rule set's field extractions
/// finish on the thread that parsed the page. A JS wrapper can retain its Document
/// after an evaluation returns, and a serial DispatchQueue can move between OS
/// threads. Each JSContext therefore owns a separate instance through its
/// LegadoJsoupBridge; it must never borrow a document from `current`.
///
/// Capacity is 1 because the access pattern is consecutive: N field rules against
/// the page currently being parsed. Holding more would multiply peak memory by the
/// number of live parsing threads for no hit-rate gain.
///
/// # Kept for the parse, not for the thread
///
/// A source's parses run on its host's serial queue, and GCD runs those queues on whichever
/// worker thread is free, so every worker that ever parsed a page kept that page until it
/// happened to parse another. The 書源檢查 keeps 32 sources parsing at once: a user with
/// 8,735 sources ran out of memory at 3.7 GB after about a hundred tables of contents
/// (Crashlytics 6dda6179). `ModernParserBridge` brackets each parse with `beginParse()`, and
/// the documents go when the outermost parse on the thread ends.
final class JsoupDocumentCache {

    private static let threadDictionaryKey = "com.yuedu.jsoupDocumentCache"
    private static let parseDepthKey = "com.yuedu.jsoupDocumentCache.parseDepth"

    /// One parse on one thread, from `beginParse()` to `end()`.
    struct ParseScope {
        fileprivate let thread: Thread

        /// Ends the parse; call it on the thread that began it (`defer` right after
        /// `beginParse()`). The outermost end forgets the thread's documents and says so.
        @discardableResult
        func end() -> Bool {
            assert(Thread.current === thread, "a parse scope ended on another thread than it began on")
            let storage = Thread.current.threadDictionary
            let depth = ((storage[JsoupDocumentCache.parseDepthKey] as? Int) ?? 1) - 1
            guard depth == 0 else {
                storage[JsoupDocumentCache.parseDepthKey] = depth
                return false
            }
            storage.removeObject(forKey: JsoupDocumentCache.parseDepthKey)
            storage.removeObject(forKey: JsoupDocumentCache.threadDictionaryKey)
            return true
        }
    }

    /// Begins a parse on this thread. A parse inside another (`parseTOCPage` reading the
    /// chapters, then the next pages, of one page) shares the outer one's documents.
    static func beginParse() -> ParseScope {
        let storage = Thread.current.threadDictionary
        storage[parseDepthKey] = ((storage[parseDepthKey] as? Int) ?? 0) + 1
        return ParseScope(thread: .current)
    }

    /// The calling thread's cache. Never hand the returned instance — or any
    /// `Document`/`Element` obtained from it — to another thread.
    static var current: JsoupDocumentCache {
        let storage = Thread.current.threadDictionary
        if let existing = storage[threadDictionaryKey] as? JsoupDocumentCache {
            return existing
        }
        let created = JsoupDocumentCache()
        storage[threadDictionaryKey] = created
        return created
    }

    private struct Entry {
        let content: String
        let baseURL: String
        let document: Document
    }

    // Scope-local diagnostics only. Hash exact parser bytes, not normalized String equality.
    // Hasher is process-seeded: compare only within one launch, never use as a cache key.
    final class DetailMetrics {
        var builds = 0, hits = 0, misses = 0, bypasses = 0
        var dom = 0.0, build = 0.0, select = 0.0, idCPU = 0.0
        var idCount = 0, propertyCount = 0
        var propertyCPU = 0.0
        private var firstPage = ""
        private var propertyPlan = ""
        private var idPlan = ""

        // Only descendant reads rooted at a literal ID. Never pass a reduced
        // response to scripts, dynamic rules, page-wide selectors or TOC parsing.
        func detailInput(_ html: String, source: BookSource) -> String {
            let r = source.ruleBookInfo
            guard r.name.hasPrefix("id."), (262144...4194304).contains(html.utf8.count) else {
                return propertyInput(html, source: source)
            }
            let start = SourcePerfTrace.threadCPU
            var reason = "rules", rows = 0, removed = 0
            defer {
                let ms = (SourcePerfTrace.threadCPU - start) * 1000
                idPlan = " idPlan=\(reason) prunedRows=\(removed == 0 ? 0 : rows) prunedBytes=\(removed)"
                    + String(format: " idPlanCpu=%.2fms", ms)
            }
            guard r.initScript.isEmpty, r.tocUrl.isEmpty else { return html }
            var targets = Set<String>()
            let fields = [r.name, r.author, r.kind, r.wordCount, r.lastChapter, r.intro, r.coverUrl]
            for rule in fields where !rule.isEmpty {
                guard rule.utf8.count <= 1024 else { return html }
                let parts = rule.components(separatedBy: "##")
                guard parts.count <= 2 else { return html }
                if parts.count == 2 {
                    let cleanup = parts[1]
                    guard !cleanup.isEmpty, !cleanup.contains("{{"), !cleanup.contains("@"),
                          !cleanup.contains("<"), !cleanup.contains("$"), !cleanup.contains("&&"),
                          !cleanup.contains("||"), !cleanup.contains("%%") else { return html }
                }
                let steps = parts[0].components(separatedBy: "@")
                guard (2...5).contains(steps.count), steps[0].hasPrefix("id."),
                      steps.last == "text" || steps.last == "src" else { return html }
                let id = String(steps[0].dropFirst(3))
                guard !id.isEmpty, id.utf8.count <= 64, id.utf8.allSatisfy({
                    (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                }) else { return html }
                for step in steps.dropFirst().dropLast() {
                    let bits = step.components(separatedBy: ".")
                    if step == "a" { continue }
                    guard (2...3).contains(bits.count), bits[0] == "tag",
                          ["h1", "h2", "p", "a", "img", "span", "div"].contains(bits[1]) else { return html }
                    if bits.count == 3 && (bits[2].isEmpty || !bits[2].utf8.allSatisfy({ (48...57).contains($0) })) { return html }
                }
                targets.insert(id.lowercased())
            }
            reason = "layout"
            let compact = html.utf8.withContiguousStorageIfAvailable { b -> String? in
                let n = b.count
                var i = 0
                while i < 65536 && i < n && !(b[i] == 60 && Self.ascii(b, i, "<dd>")) { i += 1 }
                guard i < 65536, i < n else { return nil }
                let begin = i
                func skip() {
                    while i < n && (b[i] == 32 || (9...13).contains(b[i])) { i += 1 }
                }
                func take(_ word: StaticString) -> Bool {
                    guard Self.ascii(b, i, word) else { return false }
                    i += word.utf8CodeUnitCount
                    return true
                }
                func number() -> Bool {
                    let from = i
                    while i < n && i - from < 48 {
                        if (48...57).contains(b[i]) { i += 1; continue }
                        guard i + 2 < n, b[i] >= 224 else { break }
                        let code = Int(b[i]) << 16 | Int(b[i+1]) << 8 | Int(b[i+2])
                        guard Self.chapterDigits.contains(code) else { break }
                        i += 3
                    }
                    return i > from
                }
                reason = "row"
                while take("<dd>") {
                    skip()
                    guard take("<a href="), i < n, b[i] == 34 || b[i] == 39 else { return nil }
                    let quote = b[i]; i += 1
                    let url = i
                    while i < n && b[i] != quote {
                        guard i - url < 1024, b[i] > 32, b[i] != 60, b[i] != 62 else { return nil }
                        i += 1
                    }
                    guard i > url, i < n else { return nil }
                    i += 1
                    guard take(">") else { return nil }
                    skip()
                    guard take("第"), number() else { reason = "title"; return nil }
                    if take("卷") {
                        skip()
                        guard take("第"), number() else { reason = "volume"; return nil }
                    }
                    guard take("章") else { reason = "title"; return nil }
                    while i < n && b[i] != 60 && b[i] != 0 { i += 1 }
                    guard take("</a>") else { return nil }
                    skip()
                    guard take("</dd>") else { return nil }
                    rows += 1
                    skip()
                }
                guard rows >= 256, i - begin >= n / 2, n - i <= 65536, Self.ascii(b, i, "</dl>") else {
                    reason = "mixedOrSmall"; return nil
                }
                // Probe the real HTML parser, not a regex. A marker inside a comment,
                // attribute or raw text cannot satisfy this direct-child check.
                reason = "context"
                let prefix = String(decoding: b[..<begin], as: UTF8.self)
                let marker = "probe-" + UUID().uuidString
                let probe = prefix + "<dd id='\(marker)'><a href='/'>x</a></dd></dl>"
                guard let doc = try? SwiftSoup.parse(probe, ""),
                      let markerNode = try? doc.select("dl > dd#" + marker).first(),
                      let list = markerNode.parent(), list.tagNameNormal() == "dl" else { return nil }
                let chain = [list] + list.parents().array()
                guard chain.allSatisfy({ ["dl", "div", "main", "section", "article", "body", "html", "#root"].contains($0.tagNameNormal()) }),
                      chain.allSatisfy({ !targets.contains($0.id().lowercased()) }) else { return nil }
                reason = "targets"
                guard let nodes = try? doc.select("[id]").array() else { return nil }
                let found = nodes.map { $0.id().lowercased() }.filter { targets.contains($0) }
                guard found.count == targets.count, Set(found) == targets else { return nil }
                // Do not let an injected dd implicitly close an open target or
                // repair a malformed list. Require an already closed dt before it.
                let boundary = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
                guard boundary.suffix(5).lowercased() == "</dt>",
                      let previous = try? list.select("dt").array(), previous.count == 1,
                      previous[0].parent() === list else { reason = "boundary"; return nil }
                removed = i - begin
                reason = "chapterRows"
                return prefix + String(decoding: b[i...], as: UTF8.self)
            }
            return (compact ?? nil) ?? html
        }

        private static let chapterDigits: Set<Int> = Set("零〇一二三四五六七八九十百千万两".map { digit in
            String(digit).utf8.reduce(0) { ($0 << 8) | Int($1) }
        })
        fileprivate var acceptedHead: String?

        // Only pure attribute reads. No script, scope change, dynamic substitution,
        // link rule or postprocessing may see a partial page.
        func propertyInput(_ html: String, source: BookSource) -> String {
            let r = source.ruleBookInfo
            guard r.initScript.isEmpty, r.tocUrl.isEmpty, r.name.hasPrefix("[property=\""),
                  (262144...4194304).contains(html.utf8.count) else { return html }
            let start = SourcePerfTrace.threadCPU
            var reason = "rules"
            defer {
                let ms = (SourcePerfTrace.threadCPU - start) * 1000
                propertyPlan = " propertyPlan=\(reason)" + String(format: " planCpu=%.2fms", ms)
            }
            for rule in [r.name, r.author, r.kind, r.wordCount, r.lastChapter, r.intro, r.coverUrl] where !rule.isEmpty {
                guard rule.utf8.count <= 2048 else { return html }
                for part in rule.components(separatedBy: "&&") {
                    let left = "[property=\"", right = "\"]@content"
                    guard part.hasPrefix(left), part.hasSuffix(right) else { return html }
                    let value = part.dropFirst(left.count).dropLast(right.count)
                    guard !value.isEmpty, value.utf8.allSatisfy({
                        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                            || $0 == 58 || $0 == 95 || $0 == 45
                    }) else { return html }
                }
            }
            reason = "structure"
            let prefix = html.utf8.withContiguousStorageIfAvailable { b -> String? in
                guard let end = Self.simpleHeadEnd(b) else { return nil }
                // Scan even scripts/comments conservatively. Never infer safety from
                // the diagnostic offsets or from finding the first requested value.
                for i in end..<b.count {
                    switch b[i] {
                    case 80, 112:
                        if Self.ascii(b, i, "property") { reason = "tailProperty"; return nil }
                    case 60:
                        if Self.ascii(b, i, "<base") { reason = "base"; return nil }
                    case 0: reason = "nul"; return nil
                    default: break
                    }
                }
                reason = "head"
                return String(decoding: b[..<end], as: UTF8.self)
            }
            acceptedHead = prefix ?? nil
            return acceptedHead ?? html
        }

        private static func ascii(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ word: StaticString) -> Bool {
            guard i + word.utf8CodeUnitCount <= b.count else { return false }
            for j in 0..<word.utf8CodeUnitCount {
                let c = b[i + j]
                if (65...90).contains(c) ? c + 32 != word.utf8Start[j] : c != word.utf8Start[j] { return false }
            }
            return true
        }

        // Accept a deliberately small grammar, not arbitrary HTML. Between tags
        // allow whitespace only. Raw text must have an unambiguous closing tag.
        private static func simpleHeadEnd(_ b: UnsafeBufferPointer<UInt8>) -> Int? {
            let limit = min(32768, b.count)
            var i = 0
            func space(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
            func skip() { while i < limit && space(b[i]) { i += 1 } }
            func tag(_ name: StaticString) -> Bool {
                guard ascii(b, i, name) else { return false }
                let next = i + name.utf8CodeUnitCount
                return next < limit && (space(b[next]) || b[next] == 62 || b[next] == 47)
            }
            func open(_ name: StaticString) -> Bool {
                guard tag(name) else { return false }
                i += name.utf8CodeUnitCount
                while i < limit {
                    skip()
                    guard i < limit else { return false }
                    if b[i] == 62 { i += 1; return true }
                    if ascii(b, i, "/>") { i += 2; return true }
                    let begin = i
                    while i < limit {
                        let c = b[i]
                        guard (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c)
                                || c == 45 || c == 58 || c == 95 else { break }
                        i += 1
                    }
                    guard i > begin else { return false }
                    skip()
                    if i < limit && b[i] == 61 {
                        i += 1; skip()
                        guard i < limit, b[i] == 34 || b[i] == 39 else { return false }
                        let quote = b[i]; i += 1
                        while i < limit && b[i] != quote {
                            if b[i] == 0 { return false }
                            if b[i] == 60 {
                                // Only literal breaks inside quoted values. Advance the
                                // probe without rewriting the input passed to SwiftSoup.
                                if ascii(b, i, "<br>") { i += 4 }
                                else if ascii(b, i, "<br/>") { i += 5 }
                                else if ascii(b, i, "<br />") { i += 6 }
                                else { return false }
                                continue
                            }
                            i += 1
                        }
                        guard i < limit else { return false }
                        i += 1
                    }
                }
                return false
            }
            skip()
            if ascii(b, i, "<!doctype html>") { i += 15; skip() }
            if tag("<html") {
                let begin = i
                guard open("<html") else { return nil }
                // Later html tags can merge missing attributes onto the root.
                for j in begin..<i where ascii(b, j, "property") { return nil }
                skip()
            }
            guard ascii(b, i, "<head>") else { return nil }
            i += 6
            var meta = false
            while i < limit {
                skip()
                if ascii(b, i, "</head>") {
                    let end = i + 7; i = end; skip()
                    return meta && tag("<body") ? end : nil
                }
                if tag("<meta") { guard open("<meta") else { return nil }; meta = true; continue }
                if tag("<link") { guard open("<link") else { return nil }; continue }
                let close: StaticString
                if tag("<title") { guard open("<title") else { return nil }; close = "</title>" }
                else if tag("<script") { guard open("<script") else { return nil }; close = "</script>" }
                else if tag("<style") { guard open("<style") else { return nil }; close = "</style>" }
                else { return nil }
                while i < limit && b[i] != 60 && b[i] != 0 { i += 1 }
                guard i < limit, ascii(b, i, close) else { return nil }
                i += close.utf8CodeUnitCount
            }
            return nil
        }

        private var rangeInput: String?
        private var rangeResult = ""
        private var ids = Set<String>()
        private var idsLimited = false

        func noteDetailID(_ name: String) {
            guard rangeInput != nil, !name.isEmpty else { return }
            guard name.utf8.count <= 128, ids.count < 32 || ids.contains(name) else {
                idsLimited = true
                return
            }
            ids.insert(name)
        }

        // Diagnostic byte candidates only. Comments, scripts and malformed markup
        // can mimic attributes; these offsets must never control HTML parsing.
        private func rangeSummary() -> String {
            guard let input = rangeInput, builds == 1, misses == 1,
                  propertyCount > 0 || !ids.isEmpty else { return rangeResult }
            rangeInput = nil
            let start = SourcePerfTrace.threadCPU
            let result = input.utf8.withContiguousStorageIfAvailable { bytes -> String in
                let n = bytes.count
                var head = -1, body = -1, props = 0, tail = 0, last = -1
                var hits = 0, lastID = -1, seen = Set<String>()
                func space(_ b: UInt8) -> Bool { b == 32 || (9...13).contains(b) }
                func literal(_ i: Int, _ word: StaticString) -> Bool {
                    guard i + word.utf8CodeUnitCount <= n else { return false }
                    for j in 0..<word.utf8CodeUnitCount {
                        let b = bytes[i + j]
                        if (b >= 65 && b <= 90 ? b + 32 : b) != word.utf8Start[j] { return false }
                    }
                    return true
                }
                for i in 0..<n {
                    switch bytes[i] {
                    case 60:
                        if head < 0 && literal(i, "</head>") { head = i + 7 }
                        if body < 0 && literal(i, "<body"), i + 5 < n,
                           space(bytes[i + 5]) || bytes[i + 5] == 62 { body = i }
                    case 80, 112:
                        if literal(i, "property") {
                            props += 1
                            last = i
                            if head >= 0 || body >= 0 { tail += 1 }
                        }
                    case 73, 105:
                        guard !ids.isEmpty, i > 0, space(bytes[i - 1]), literal(i, "id") else { continue }
                        var j = i + 2
                        while j < n && space(bytes[j]) { j += 1 }
                        guard j < n, bytes[j] == 61 else { continue }
                        j += 1
                        while j < n && space(bytes[j]) { j += 1 }
                        guard j < n else { continue }
                        let quote: UInt8 = bytes[j] == 34 || bytes[j] == 39 ? bytes[j] : 0
                        if quote != 0 { j += 1 }
                        let begin = j
                        while j < n && j - begin <= 128 {
                            let b = bytes[j]
                            if quote == 0 ? (space(b) || b == 62) : b == quote { break }
                            j += 1
                        }
                        guard j > begin, j - begin <= 128, j < n else { continue }
                        let value = String(decoding: bytes[begin..<j], as: UTF8.self)
                        if ids.contains(value) {
                            hits += 1
                            seen.insert(value)
                            lastID = begin
                        }
                    default: break
                    }
                }
                return " headEndByte=\(head) bodyStartByte=\(body) propertyLastByte=\(last)"
                    + " propertyCandidates=\(props) propertyTailCandidates=\(tail)"
                    + " idTargets=\(ids.count) idSeen=\(seen.count) idCandidates=\(hits)"
                    + " idLastByte=\(lastID) idDuplicates=\(hits - seen.count) idLimited=\(idsLimited)"
            }
            let elapsed = (SourcePerfTrace.threadCPU - start) * 1000
            rangeResult = (result ?? " rangeScan=noncontiguous") + String(format: " rangeScanCpu=%.2fms", elapsed)
            return rangeResult
        }

        static func page(_ html: String, base: String) -> String {
            func fingerprint(_ text: String) -> String {
                var hash = Hasher()
                var bytes = text
                bytes.withUTF8 { hash.combine(bytes: UnsafeRawBufferPointer($0)) }
                return String(UInt(bitPattern: hash.finalize()), radix: 16)
            }
            return " pageFingerprint=\(fingerprint(html)) baseFingerprint=\(fingerprint(base)) domBytes=\(html.utf8.count)"
        }

        func record(_ status: String, html: String, base: String, start: Double, parseStart: Double) {
            let end = SourcePerfTrace.threadCPU
            dom += end - start
            if status == "hit" { hits += 1 }
            else {
                builds += 1
                build += end - parseStart
                if status == "miss" { misses += 1 } else { bypasses += 1 }
            }
            if firstPage.isEmpty {
                firstPage = Self.page(html, base: base)
                if status == "miss", (262144...4194304).contains(html.utf8.count) {
                    rangeInput = html
                }
            } else if status != "hit" {
                rangeInput = nil
            }
        }

        var summary: String {
            guard builds + hits + idCount > 0 || select > 0 else { return "" }
            func ms(_ seconds: Double) -> String { String(format: "%.2fms", seconds * 1000) }
            return " domCpu=\(ms(dom)) domBuildCpu=\(ms(build)) domBuilds=\(builds)"
                + " domCacheHits=\(hits) domCacheMisses=\(misses) domBypass=\(bypasses)"
                + " defaultSelectCpu=\(ms(select)) idLookupCpu=\(ms(idCPU)) idLookupCount=\(idCount)"
                + " propertyWalks=\(propertyCount) propertyCpu=\(ms(propertyCPU))"
                + firstPage + propertyPlan + idPlan + rangeSummary()
        }
    }

    var detailMetrics: DetailMetrics?
    private var entry: Entry?
    private let minimumCacheableLength = 4096

    /// Keep this instance and all documents it returns within the same serial owner.
    init() {}

    /// Parse-or-reuse. `content` must already be in its final parse form
    /// (callers that truncate for SwiftSoup pass the truncated string).
    func document(for content: String, baseURL: String) throws -> Document {
        try lookup(for: content, baseURL: baseURL).document
    }

    func lookup(for content: String, baseURL: String) throws -> (document: Document, status: String) {
        let trace = detailMetrics
        let start = trace == nil ? 0 : SourcePerfTrace.threadCPU
        guard trace?.acceptedHead == content || content.index(content.startIndex, offsetBy: minimumCacheableLength,
                            limitedBy: content.endIndex) != nil else {
            let before = trace == nil ? 0 : SourcePerfTrace.threadCPU
            let document = try SwiftSoup.parse(content, baseURL)
            trace?.record("bypass", html: content, base: baseURL, start: start, parseStart: before)
            return (document, "bypass")
        }

        if let entry, entry.baseURL == baseURL, entry.content == content {
            trace?.record("hit", html: content, base: baseURL, start: start, parseStart: 0)
            return (entry.document, "hit")
        }

        let before = trace == nil ? 0 : SourcePerfTrace.threadCPU
        let document = try SwiftSoup.parse(content, baseURL)
        trace?.record("miss", html: content, base: baseURL, start: start, parseStart: before)
        entry = Entry(content: content, baseURL: baseURL, document: document)
        return (document, "miss")
    }

    /// Forget `document` once a script has changed it (`LegadoJsoupElement`'s jsoup mutators):
    /// it no longer matches the markup it was parsed from, so the next parse of that markup
    /// must not get it back.
    func evict(_ document: Document) {
        if entry?.document === document { entry = nil }
    }
}
