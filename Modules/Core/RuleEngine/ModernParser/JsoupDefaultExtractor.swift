import Foundation
import SwiftSoup

private let maxHtmlLengthForParsing = 4_194_304

extension String {
    func truncatedForSwiftSoup() -> String {
        limitedHTML(maxCharacters: maxHtmlLengthForParsing)
    }

    func limitedHTML(maxCharacters limit: Int) -> String {
        guard utf8.count > limit,
              let cut = index(startIndex, offsetBy: limit, limitedBy: endIndex),
              cut != endIndex else { return self }
        return String(self[..<cut])
    }
}

// MARK: - JsoupDefaultExtractor

/// Complete implementation of Legado's custom JSOUP-like syntax — the DEFAULT
/// extraction mode when no prefix is specified.
///
/// ## Syntax Overview
///
/// **Element selection** (steps chained with `@`):
/// - `class.className`  — select by class name
/// - `id.idName`        — select by ID
/// - `tag.tagName`      — select by tag
/// - `text.keyword`     — select elements containing text
/// - `children`         — get child elements
/// - bare `tagName`     — fallback to CSS select
///
/// **Index/filter** (appended to a step):
/// - `.0`, `.-1`             — legacy dot-index
/// - `!0:3`                  — legacy exclude-index
/// - `[0]`, `[-1]`           — bracket single index
/// - `[0,2,5]`               — bracket multiple indices
/// - `[!0]`, `[!0:3]`        — bracket exclude
/// - `[0:5]`, `[0:10:2]`     — bracket range (start:end:step)
///
/// **Attribute extraction** (last step after `@`):
/// - `text`, `textNodes`, `ownText`
/// - `html` / `innerHtml`, `outerHtml`, `all`
/// - any attribute name (e.g. `href`, `src`, `data-id`)
///
/// Reference: `io.legado.app.model.analyzeRule.AnalyzeByJSoup`
struct JsoupDefaultExtractor: RuleExtractor {
    var detailIDWalk = false

    // MARK: - RuleExtractor Protocol

    /// Every HTML rule without another mode's prefix: Legado's default mode is `AnalyzeByJSoup`
    /// whatever the rule looks like — `class.x@tag.a@href`, `ul li`, `div.item > a`, `#list a`
    /// — and `getElementsSingle` hands a step it does not recognise to `select`. A rule that is
    /// only a `##` regex has no selector and is `RegexExtractor`'s.
    func canHandle(rule: String) -> Bool {
        let mainRule = (rule.components(separatedBy: "##").first ?? rule)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mainRule.isEmpty else { return false }
        let lowered = mainRule.lowercased()
        let otherModes = ["@css:", "@xpath:", "@json:", "@js:", "<js>", "$.", "$[", "//"]
        return !otherModes.contains(where: { lowered.hasPrefix($0) })
    }

    func extractList(from content: String, rule: String, baseURL: String) throws -> [String] {
        guard !rule.isEmpty else { return [] }
        let doc = try JsoupDocumentCache.current.document(
            for: content.truncatedForSwiftSoup(), baseURL: baseURL)
        return try extractList(from: doc, rule: rule, baseURL: baseURL)
    }

    /// `AnalyzeByJSoup(element)`: the rule runs against `root` itself — the page's document, or
    /// an element an earlier rule step selected (`RuleHTMLElement`).
    func extractList(from root: Element, rule: String, baseURL: String) throws -> [String] {
        guard !rule.isEmpty else { return [] }
        if shouldExtractValuesForList(rule: rule) {
            return try getStringList(from: root, rule: rule, baseURL: baseURL)
        }
        let elements = try getElements(from: root, rule: rule)
        return try elements.array().compactMap { el in
            let html = try el.outerHtml()
            return html.isEmpty ? nil : html
        }
    }

    /// The elements a list rule selects, for `getElements`, or nil when its last step reads a
    /// value (`extractList` decides the same way): such a list is its values.
    func extractElements(from root: Element, rule: String, toc: TOCSteps? = nil) throws -> [Element]? {
        guard !rule.isEmpty else { return [] }
        if shouldExtractValuesForList(rule: rule) { return nil }
        if let toc { return try selectTOC(root, rule: rule, trace: toc) }
        return try getElements(from: root, rule: rule).array()
    }

    /// Legado's `AnalyzeByJSoup.getStringList` (legado, MD3 and Sigma agree): the last `@` step
    /// is always the value to take — `text`, `html`, … or any attribute name — and `&&`, `||`
    /// and `%%` join, pick or interleave the pieces. `extractList` also serves `getElements`,
    /// so it has to guess whether the last step selects or reads, and only a few attribute
    /// names count as reading: `tag.option@value` (a page-select TOC's next pages) came back
    /// empty.
    func extractValueList(from content: String, rule: String, baseURL: String) throws -> [String] {
        guard !rule.isEmpty else { return [] }
        let doc = try JsoupDocumentCache.current.document(
            for: content.truncatedForSwiftSoup(), baseURL: baseURL)
        return try extractValueList(from: doc, rule: rule, baseURL: baseURL)
    }

    func extractValueList(from root: Element, rule: String, baseURL: String) throws -> [String] {
        guard !rule.isEmpty else { return [] }
        // Legado's `SourceRule.isCss`: an `@css:` rule reads every piece as CSS. A rule module
        // writes the prefix on each alternative instead (narou's TOC title), so a piece's own
        // prefix counts too; those pieces go to `CssExtractor`, the one CSS reader.
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        let isCss = Self.hasCSSPrefix(trimmed)
        let analyzer = RuleAnalyzer(data: isCss ? String(trimmed.dropFirst(5)) : trimmed)
        let pieces = analyzer.splitRule("&&", "||", "%%")
        var results: [[String]] = []
        for piece in pieces {
            let values = isCss || Self.hasCSSPrefix(piece)
                ? try CssExtractor().extractList(from: root, rule: piece, baseURL: baseURL)
                : try getStringList(from: root, rule: piece, baseURL: baseURL)
            guard !values.isEmpty else { continue }
            results.append(values)
            if analyzer.elementsType == "||" { break }
        }
        guard analyzer.elementsType == "%%" else { return results.flatMap { $0 } }
        return RuleSyntaxParser.interleaveByFirst(results)
    }

    /// Legado's `AnalyzeByJSoup.getString`: every value, joined with "\n". A link read takes
    /// `extractValueList(...).first` instead (`getString0`).
    func extractValue(from content: String, rule: String, baseURL: String) throws -> String {
        try extractValueList(from: content, rule: rule, baseURL: baseURL).joined(separator: "\n")
    }

    private static func hasCSSPrefix(_ rule: String) -> Bool {
        rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("@css:")
    }

    // MARK: - Element Selection Pipeline

    /// Chain ALL rule steps as element selections. Used by `extractList`.
    private func getElements(from element: Element, rule: String) throws -> Elements {
        let analyzer = RuleAnalyzer(data: rule)
        analyzer.trim()
        let steps = analyzer.splitRule("@")

        if steps.count <= 1 {
            let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
            return try getElementsSingle(from: element, rule: trimmed)
        }

        var current = [element]
        for step in steps {
            var next: [Element] = []
            for el in current {
                next.append(contentsOf: try getElementsSingle(from: el, rule: step).array())
            }
            current = next
        }

        let result = Elements()
        for el in current { result.add(el) }
        return result
    }

    /// Chain all-but-last steps as element selection, last step as attribute
    /// extraction. Used by `extractValue`.
    private func getStringList(
        from element: Element,
        rule: String,
        baseURL: String
    ) throws -> [String] {
        guard !rule.isEmpty else {
            let data = element.data()
            return data.isEmpty ? [] : [data]
        }

        let analyzer = RuleAnalyzer(data: rule)
        analyzer.trim()
        let steps = analyzer.splitRule("@")
        guard !steps.isEmpty else { return [] }

        var current = [element]
        let lastIndex = steps.count - 1

        for i in 0..<lastIndex {
            var next: [Element] = []
            for el in current {
                next.append(contentsOf: try getElementsSingle(from: el, rule: steps[i]).array())
            }
            current = next
        }

        // No element-selection steps and the last rule is a bare attribute (e.g. a
        // bookUrl rule of `href` where the list element already IS the `<a>`).
        // `extractValue` re-parsed that element's outerHtml into a synthetic
        // `<html><body>…</body></html>` document, so reading `href` off the
        // document root yields "". Descend to the fragment's single root element
        // so the attribute resolves against the original element — matching
        // Legado, which keeps the element instead of re-serialising it.
        // Content keywords (text/html/…) read from the subtree and already work
        // on the document wrapper, so they are intentionally left untouched.
        if lastIndex == 0, let document = element as? Document, let body = document.body() {
            let lastStep = steps[lastIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let contentKeywords: Set<String> = [
                "text", "textnodes", "owntext", "html", "innerhtml", "outerhtml", "all",
            ]
            if !contentKeywords.contains(lastStep) {
                let roots = body.children().array()
                if roots.count == 1 {
                    current = roots
                }
            }
        }

        guard !current.isEmpty else { return [] }

        let elements = Elements()
        for el in current { elements.add(el) }
        return try getResultLast(from: elements, lastRule: steps[lastIndex], baseURL: baseURL)
    }

    // MARK: - Single-Step Element Selection (port of ElementsSingle)

    final class TOCSteps {
        var records: [String] = []
    }

    private struct Step {
        let parsed: ParsedSingleRule
        let type: String
        let name: String
        let walkClass: [UInt8]?
        let walkID: Bool

        init(_ rule: String, toc: Bool) {
            let parsed = JsoupDefaultExtractor.parseSingleRule(rule)
            let parts = parsed.beforeRule.components(separatedBy: ".")
            let type = parts[0].lowercased()
            let name = parts.count > 1 ? parts[1] : ""
            self.parsed = parsed
            self.type = type
            self.name = name
            walkID = toc && type == "id" && !name.isEmpty
            if toc, parts.count == 2, type == "class" || type.isEmpty,
               let first = name.utf8.first, first == 95 || (65...90).contains(first) || (97...122).contains(first),
               name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                   || (48...57).contains($0) || $0 == 45 || $0 == 95 }) {
                walkClass = Array(name.lowercased().utf8)
            } else { walkClass = nil }
        }

        var mode: String {
            if walkID { return "idWalk" }
            if walkClass != nil { return "classWalk" }
            return ["tag", "class", "children", "text", "id"].contains(type) ? type : "css"
        }
    }

    private struct IDStats {
        var visited = 0, lazyMiss = 0, fallback = 0
        var trace: String {
            " idRead=lazyGuard idVisited=\(visited) idLazyMiss=\(lazyMiss) idFallback=\(fallback) idNoAttrs=\(visited - lazyMiss - fallback)"
        }
    }

    // Iterative preorder, including the search root. Do not build page-wide indexes.
    private func walk(_ root: Element, step: Step, stats: inout IDStats) throws -> [Element] {
        var stack = [root], found: [Element] = []
        while let node = stack.popLast() {
            if let key = step.walkClass {
                if node.hasClass(key) {
                    // SwiftSoup indexes each occurrence, including repeated class tokens.
                    let value = try node.attr("class")
                    let tokens = value.utf8.split { $0 == 32 || (9...13).contains($0) }
                    if tokens.count > 1 {
                        for token in tokens where token.elementsEqual(key, by: { byte, target in
                            ((65...90).contains(byte) ? byte + 32 : byte) == target
                        }) { found.append(node) }
                    } else { found.append(node) }
                }
            } else {
                stats.visited += 1
                let lookup = node.tocIDLookup()
                if lookup.lazyMiss { stats.lazyMiss += 1 }
                if let value = lookup.value {
                    stats.fallback += 1
                    if value == step.name { found.append(node) }
                }
            }
            for child in node.getChildNodes().reversed() {
                if let element = child as? Element { stack.append(element) }
            }
        }
        return found
    }

    private func selectTOC(_ root: Element, rule: String, trace: TOCSteps) throws -> [Element] {
        let analyzer = RuleAnalyzer(data: rule)
        analyzer.trim()
        var rules = analyzer.splitRule("@")
        if rules.count <= 1 { rules = [rule.trimmingCharacters(in: .whitespacesAndNewlines)] }
        var current = [root]
        for (index, raw) in rules.enumerated() {
            guard !current.isEmpty else { break }
            let start = SourcePerfTrace.threadCPU
            let step = Step(raw, toc: true)
            let filtered = step.parsed.split != " "
            var next: [Element] = []
            var filterCPU = 0.0
            var stats = IDStats()
            for parent in current {
                var matches: [Element]
                if step.walkID || step.walkClass != nil {
                    matches = try walk(parent, step: step, stats: &stats)
                } else {
                    matches = try selectSingle(parent, step: step)
                }
                if filtered {
                    let before = current.count == 1 ? SourcePerfTrace.threadCPU : 0
                    matches = Self.applyIndexFilter(parsed: step.parsed, to: matches).array()
                    if current.count == 1 { filterCPU = SourcePerfTrace.threadCPU - before }
                }
                if current.count == 1 { next = matches }
                else { next.append(contentsOf: matches) }
            }
            let elapsed = SourcePerfTrace.threadCPU - start
            func ms(_ value: Double) -> String { String(format: "%.2fms", value * 1000) }
            let filter = filtered && current.count > 1 ? "included" : ms(filterCPU)
            let merge = current.count > 1 ? "included" : "0ms"
            trace.records.append("step=\(index) stepMode=\(step.mode) stepIn=\(current.count) stepOut=\(next.count)"
                + (step.walkID ? stats.trace : "")
                + " stepCpu=\(ms(elapsed)) filterCpu=\(filter) mergeCpu=\(merge)")
            current = next
        }
        return current
    }
    /// Process one rule step like `class.content`, `tag.div.0`, `tag.p[-1]`.
    private func getElementsSingle(from element: Element, rule: String) throws -> Elements {
        let trace = detailIDWalk ? JsoupDocumentCache.current.detailMetrics : nil
        let start = trace == nil ? 0 : SourcePerfTrace.threadCPU
        let step = Step(rule, toc: false)
        defer {
            if let trace {
                let elapsed = SourcePerfTrace.threadCPU - start
                trace.select += elapsed
                if step.type == "id" {
                    trace.idCount += 1
                    trace.idCPU += elapsed
                    trace.noteDetailID(step.name)
                }
            }
        }
        return Self.applyIndexFilter(parsed: step.parsed, to: try selectSingle(element, step: step))
    }

    // Only a standalone quoted [property="..."] selector. Keep CSS matching semantics,
    // including trim/case handling, root inclusion and duplicate nodes in document order.
    private func detailPropertyMatches(_ root: Element, _ query: String) -> [Element]? {
        let prefix = "[property=\""
        guard query.hasPrefix(prefix), query.hasSuffix("\"]") else { return nil }
        let value = query.dropFirst(prefix.count).dropLast(2)
        guard !value.isEmpty, value.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                || byte == 58 || byte == 95 || byte == 45
        }), let evaluator = try? QueryParser.parse(query) else { return nil }
        var stack = [root], matches: [Element] = []
        do {
            while let node = stack.popLast() {
                if node.mayHaveDetailProperty(), try evaluator.matches(root, node) {
                    matches.append(node)
                }
                for child in node.getChildNodes().reversed() {
                    if let element = child as? Element { stack.append(element) }
                }
            }
        } catch { return nil }
        return matches
    }

    private func selectSingle(_ element: Element, step: Step) throws -> [Element] {
        let parsed = step.parsed

        var elements: [Element]

        if parsed.beforeRule.isEmpty {
            // Empty prefix or pure index → children
            elements = element.children().array()
        } else {
            // Legado's `beforeRule.split(".")`: the type, then the name — and nothing after a
            // second dot. 瀚海书阁 (YCK1330 index 88) reads its book link with
            // `tag.div.bg-light-secondary@onclick`, which Legado runs as `getElementsByTag("div")`;
            // taking `div.bg-light-secondary` as the tag name matched nothing.
            let type = step.type
            let name = step.name

            switch type {
            case "children":
                elements = element.children().array()
            case "class":
                if name.contains(" ") {
                    // Legado multi-class: `class.a b c` matches an element carrying
                    // ALL of classes a, b, c (e.g. yodu's `class.g_row lis-mn j_bookList`).
                    // SwiftSoup's getElementsByClass takes a single class name, so a
                    // space-joined name matches nothing — translate to a CSS compound
                    // selector `.a.b.c` instead.
                    let selector = "." + name
                        .split(separator: " ")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .joined(separator: ".")
                    elements = (try? element.select(selector).array()) ?? []
                } else {
                    elements = try element.getElementsByClass(name).array()
                }
            case "tag":
                elements = try element.getElementsByTag(name).array()
            case "id":
                if detailIDWalk && !name.isEmpty {
                    var stats = IDStats()
                    return try walk(element, step: step, stats: &stats)
                }
                // Legado's `Collector.collect(Evaluator.Id(name), temp)`: every element with that
                // id, the element itself included, as jsoup's collectors include it.
                elements = try element.getAllElements().array().filter { try $0.attr("id") == name }
            case "text":
                elements = try element.getElementsContainingOwnText(name).array()
            default:
                if detailIDWalk, parsed.beforeRule.hasPrefix("[property=") {
                    let trace = JsoupDocumentCache.current.detailMetrics
                    let start = trace == nil ? 0 : SourcePerfTrace.threadCPU
                    if let found = detailPropertyMatches(element, parsed.beforeRule) {
                        if let trace {
                            trace.propertyCount += 1
                            trace.propertyCPU += SourcePerfTrace.threadCPU - start
                        }
                        return found
                    }
                }
                // Unrecognised prefix → treat whole string as CSS selector
                elements = try element.select(parsed.beforeRule).array()
            }
        }

        return elements
    }

    // MARK: - Index Filtering

    /// Build a de-duplicated, ordered index set and apply select / exclude.
    ///
    /// Port of the index-resolution logic in `AnalyzeByJSoup.getElementsSingle`.
    static func applyIndexFilter(parsed: ParsedSingleRule, to elements: [Element]) -> Elements {
        let len = elements.count
        let result = Elements()
        guard len > 0 else { return result }

        // No filter requested
        if parsed.split == " " {
            for el in elements { result.add(el) }
            return result
        }

        // Resolve raw index descriptors → concrete, in-bounds indices
        var indexList: [Int] = []
        var seen = Set<Int>()

        /// Append `idx` if within bounds and not yet seen.
        func addResolved(_ raw: Int) {
            let resolved: Int
            if raw >= 0 && raw < len {
                resolved = raw
            } else if raw < 0 && len >= -raw {
                resolved = raw + len
            } else {
                return
            }
            if seen.insert(resolved).inserted {
                indexList.append(resolved)
            }
        }

        if parsed.indexes.isEmpty {
            // Legacy dot-notation — stored right-to-left, iterate backward
            for ix in stride(from: parsed.indexDefault.count - 1, through: 0, by: -1) {
                addResolved(parsed.indexDefault[ix])
            }
        } else {
            // Bracket notation — stored right-to-left, iterate backward
            for ix in stride(from: parsed.indexes.count - 1, through: 0, by: -1) {
                switch parsed.indexes[ix] {
                case .range(let startX, let endX, let stepX):
                    var s = startX ?? 0
                    if s < 0 { s += len }
                    var e = endX ?? (len - 1)
                    if e < 0 { e += len }

                    // Both endpoints out of bounds on the same side → skip
                    if (s < 0 && e < 0) || (s >= len && e >= len) { continue }

                    // Clamp to valid range
                    s = max(0, min(s, len - 1))
                    e = max(0, min(e, len - 1))

                    if s == e || stepX >= len {
                        if seen.insert(s).inserted { indexList.append(s) }
                        continue
                    }

                    let step: Int
                    if stepX > 0 {
                        step = stepX
                    } else if -stepX < len {
                        step = stepX + len
                    } else {
                        step = 1
                    }

                    if e > s {
                        var i = s
                        while i <= e {
                            if seen.insert(i).inserted { indexList.append(i) }
                            i += step
                        }
                    } else {
                        var i = s
                        while i >= e {
                            if seen.insert(i).inserted { indexList.append(i) }
                            i -= step
                        }
                    }

                case .single(let raw):
                    addResolved(raw)
                }
            }
        }

        // Apply select vs. exclude
        if parsed.split == "!" {
            let excludeSet = Set(indexList)
            for i in 0..<len where !excludeSet.contains(i) {
                result.add(elements[i])
            }
        } else {
            for idx in indexList {
                result.add(elements[idx])
            }
        }

        return result
    }

    // MARK: - Attribute Extraction

    /// Extract text / attribute from elements based on the last rule step.
    ///
    /// Port of `AnalyzeByJSoup.getResultLast`.
    private func getResultLast(
        from elements: Elements,
        lastRule: String,
        baseURL: String
    ) throws -> [String] {
        var results: [String] = []
        let rule = lastRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = rule.lowercased()

        switch lowered {
        case "text":
            for element in elements.array() {
                let text = htmlElementToText(element)
                if !text.isEmpty { results.append(text) }
            }

        case "textnodes":
            for element in elements.array() {
                let texts = element.textNodes().compactMap { node -> String? in
                    let t = node.getWholeText().trimmingCharacters(in: .whitespaces)
                    return t.isEmpty ? nil : t
                }
                if !texts.isEmpty {
                    results.append(texts.joined(separator: "\n"))
                }
            }

        case "owntext":
            for element in elements.array() {
                let text = element.ownText()
                if !text.isEmpty { results.append(text) }
            }

        case "html", "innerhtml":
            // Matches Legado: strip scripts/styles then return outerHtml
            try elements.select("script").remove()
            try elements.select("style").remove()
            let html = try elements.outerHtml()
            if !html.isEmpty { results.append(html) }

        case "all":
            let html = try elements.outerHtml()
            results.append(html)

        case "outerhtml":
            for element in elements.array() {
                let html = try element.outerHtml()
                if !html.isEmpty { results.append(html) }
            }

        default:
            // Any attribute (href, src, data-*, …) as written: Legado's `AnalyzeByJSoup` returns
            // `element.attr(lastRule)`, and only a URL read (`getString(isUrl = true)`) makes it
            // absolute, at the end of the whole rule (legado-E, MD3, Sigma and upstream agree).
            // Resolving here handed the absolute URL to a following `<js>` that prefixes the
            // host itself — 瀚海书阁's `a@href` + `<js>'https://host' + result` fetched
            // `https://hosthttps://host/…`.
            for element in elements.array() {
                let value = try element.attr(rule)
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || results.contains(trimmed) { continue }
                results.append(trimmed)
            }
        }

        return results
    }

    private func shouldExtractValuesForList(rule: String) -> Bool {
        let analyzer = RuleAnalyzer(data: rule)
        analyzer.trim()
        let steps = analyzer.splitRule("@")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = steps.last else { return false }
        let lowered = last.lowercased()
        return [
            "text", "textnodes", "owntext",
            "html", "innerhtml", "all", "outerhtml",
            "href", "src",
        ].contains(lowered)
        || lowered.hasPrefix("data-")
        || (lowered.hasPrefix("attr(") && lowered.hasSuffix(")"))
    }

    // MARK: - Rule Parsing Types

    /// Result of parsing a single rule step's index notation.
    struct ParsedSingleRule {
        var beforeRule: String = ""
        /// `.` = select, `!` = exclude, ` ` = no filter
        var split: Character = "."
        /// Legacy dot-notation indices (populated right-to-left).
        var indexDefault: [Int] = []
        /// Bracket-notation indices (populated right-to-left).
        var indexes: [IndexItem] = []

        enum IndexItem {
            case single(Int)
            case range(start: Int?, end: Int?, step: Int)
        }
    }

    // MARK: - Index Notation Parser

    /// Parse a single rule step, separating the element selector from index
    /// notation.
    ///
    /// Handles two formats:
    /// 1. **Bracket**: `tag.div[-1, 0:5:2]`
    /// 2. **Legacy**:  `tag.div.-1:10:2` or `tag.div!0:3`
    ///
    /// Faithful port of `AnalyzeByJSoup.ElementsSingle.findIndexSet()`.
    static func parseSingleRule(_ rule: String) -> ParsedSingleRule {
        var result = ParsedSingleRule()
        let chars = Array(rule.trimmingCharacters(in: .whitespaces))
        var len = chars.count
        var curMinus = false
        var numStr = ""
        var curList: [Int?] = []

        guard !chars.isEmpty else {
            result.split = " "
            return result
        }

        let isBracket = chars.last == "]"

        if isBracket {
            // ── Bracket notation: [index,...] ──
            len -= 1 // skip trailing ']'

            bracketLoop: while len > 0 {
                len -= 1
                let ch = chars[len]
                if ch == " " { continue }

                if ch >= "0" && ch <= "9" {
                    numStr = String(ch) + numStr
                } else if ch == "-" {
                    curMinus = true
                } else {
                    let curInt: Int?
                    if numStr.isEmpty {
                        curInt = nil
                    } else {
                        let n = Int(numStr) ?? 0
                        curInt = curMinus ? -n : n
                    }

                    switch ch {
                    case ":":
                        // Right end of a range or the step value
                        curList.append(curInt)

                    default:
                        // Finish one index entry
                        if curList.isEmpty {
                            guard let ci = curInt else {
                                // Not a valid index → break out
                                break bracketLoop
                            }
                            result.indexes.append(.single(ci))
                        } else {
                            // Build range Triple(start, end, step)
                            // curList was filled right-to-left:
                            //   1 item  → [end]           → step = 1
                            //   2 items → [step, end]     → step = curList[0]
                            let step = curList.count >= 2 ? (curList[0] ?? 1) : 1
                            let end = curList.last!
                            result.indexes.append(.range(start: curInt, end: end, step: step))
                            curList.removeAll()
                        }

                        if ch == "!" {
                            result.split = "!"
                            // Skip whitespace to reach '['
                            while len > 0 {
                                len -= 1
                                if chars[len] != " " { break }
                            }
                            if len >= 0 && chars[len] == "[" {
                                result.beforeRule = len > 0
                                    ? String(chars[0..<len])
                                    : ""
                                return result
                            }
                            // Malformed → fall through
                            break bracketLoop
                        }

                        if ch == "[" {
                            result.beforeRule = len > 0
                                ? String(chars[0..<len])
                                : ""
                            return result
                        }

                        if ch != "," {
                            break bracketLoop
                        }
                    }

                    numStr = ""
                    curMinus = false
                }
            }

        } else {
            // ── Legacy dot / bang notation ──
            legacyLoop: while len > 0 {
                len -= 1
                let ch = chars[len]
                if ch == " " { continue }

                if ch >= "0" && ch <= "9" {
                    numStr = String(ch) + numStr
                } else if ch == "-" {
                    curMinus = true
                } else {
                    if (ch == "!" || ch == "." || ch == ":") && !numStr.isEmpty {
                        let n = Int(numStr) ?? 0
                        result.indexDefault.append(curMinus ? -n : n)
                        if ch != ":" {
                            result.split = ch
                            result.beforeRule = String(chars[0..<len])
                            return result
                        }
                    } else {
                        break legacyLoop
                    }

                    numStr = ""
                    curMinus = false
                }
            }
        }

        // No valid index found — entire string is the selector
        result.split = " "
        result.beforeRule = String(chars)
        return result
    }
}
