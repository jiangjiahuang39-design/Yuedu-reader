import Foundation
import Testing
import SwiftSoup
@testable import yuedu_app

/// Where a slow `toc.rules` goes: the per-row rule loop. This is a 七猫官方-shaped source — a
/// JSON catalogue body, a JS `chapterList`, `$.title` for names and a JS `chapterUrl` that
/// base64-encodes one `data:` payload per chapter (the shape `ModernParserTests` pins). It times
/// `parseTOC` at two sizes and reports ms/chapter, so the `toc.rules` line's `rows=` / `js=`
/// counts can be read against a number on a real device. No network: the body is the API JSON.
///
/// Timings are reported, not asserted (Debug build: read ratios and ms/chapter, not a budget).
@Suite("TOC parse timing", .serialized)
struct TOCParseTimingTests {

    private static let baseURL = "https://toc-timing.test/api/book"

    private static func source() -> BookSource {
        var source = BookSource(
            bookSourceUrl: "https://toc-timing.test#\(UUID().uuidString)",
            bookSourceName: "TOC timing 七猫-shaped"
        )
        source.ruleToc.chapterList = "$.data"
        source.ruleToc.chapterName = "$.title"
        // 七猫官方 v3.1's chapterUrl as the app gets it: two `{{…}}` JSONPath templates
        // pasted into the script source before it runs, then one base64 payload per row.
        source.ruleToc.chapterUrl = """
        @js:
        var cid='{{$.item_id}}';var cmd5='{{$.token}}';
        'data:;base64,'+java.base64Encode(cid+'/'+cmd5)+',{"type":"qm"}';
        """
        return source
    }

    /// The catalogue as the API answers it: one JSON object per chapter, ~200 B each at the
    /// titles this fixture uses — the same bytes-per-chapter `/catalog` bodies have on device.
    private static func catalog(chapters: Int) -> String {
        var items: [String] = []
        items.reserveCapacity(chapters)
        for index in 0..<chapters {
            items.append(
                #"{"item_id":\#(17059456960000 + index),"token":"af0482534f7ac33b002fb03a0951f43c","title":"第\#(index + 1)章 标题"}"#
            )
        }
        return #"{"data":["#
            + items.joined(separator: ",")
            + "]}"
    }

    private static func median(runs: Int = 3, _ work: () throws -> Void) rethrows -> Double {
        var samples: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            try work()
            let elapsed = ContinuousClock.now - start
            samples.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        }
        return samples.sorted()[samples.count / 2]
    }

    @Test("a 七猫-shaped TOC costs a flat amount per chapter")
    func perChapterCostIsFlat() throws {
        let source = Self.source()
        let bridge = ModernParserBridge(source: source)
        var cells: [String] = []
        var perChapter: [Double] = []
        for count in [1000, 5000] {
            let json = Self.catalog(chapters: count)
            var chapters: [OnlineChapterRef] = []
            let ms = try Self.median {
                chapters = try bridge.parseTOC(html: json, baseURL: Self.baseURL, source: source)
            }
            #expect(chapters.count == count)
            #expect(chapters.first?.title == "第1章 标题")
            #expect(chapters.last?.title == "第\(count)章 标题")
            #expect(chapters.allSatisfy { $0.url.hasPrefix("data:;base64,") })
            let each = ms / Double(count)
            perChapter.append(each)
            cells.append("\(count)=\(String(format: "%.0f", ms))ms/\(String(format: "%.2f", each))ms")
        }
        print("TOC-JS-ROW \(cells.joined(separator: " "))")
        // 5× the rows at the same cost per row: a super-linear loop (the shape the general-sibling
        // TOC rule once had) shows up here as the ratio leaving 1. The 3× bound leaves room for a
        // Debug simulator's noise while still catching a quadratic.
        let ratio = perChapter[1] / perChapter[0]
        #expect(ratio < 3, "per-chapter cost grew \(ratio)× from 1000 to 5000 rows: \(cells)")
    }

    @Test("a simple field reads the same text as the general rule pipeline")
    func simpleFieldMatchesPipeline() throws {
        let engine = ModernRuleEngine()
        let row: [String: Any] = [
            "title": "第1章 标题", "words": 12345, "nested": ["name": "内层"]
        ]
        engine.setElementContent(row)
        for rule in [
            "$.title", "$.words", "$.missing", "{{$.words}} 字", "{{$.title}}",
            "{{$.nested.name}}", "{{$.words}}{{$.title}}"
        ] {
            let rules = engine.splitSourceRule(rule)
            guard let field = ModernParserBridge.SimpleField.make(rules) else {
                Issue.record("expected a simple field for \(rule)")
                continue
            }
            #expect(field.evaluate(row as NSDictionary) == engine.getString(ruleList: rules),
                    "\(rule)")
        }
    }

    @Test("a JS expression, a ## tail or a selector is not a simple field")
    func simpleFieldGate() {
        let engine = ModernRuleEngine()
        func simple(_ rule: String) -> Bool {
            ModernParserBridge.SimpleField.make(engine.splitSourceRule(rule)) != nil
        }
        #expect(simple("$.title"))
        #expect(simple("{{$.words}} 字"))
        // A `##` tail inside a `{{…}}` expression is handled by `.pathWithTail` now.
        #expect(simple("{{$.serialName##正文卷.##}}"))
        // But a non-template rule with a top-level `##` still stays on the general path.
        #expect(!simple("$.title##\\s+##"))
        #expect(!simple("$.title@js:'x'"))
        // C1: pure java.getString('$.key') expressions now build a `.rowExpression` SimpleField.
        #expect(simple("{{java.getString('$.isFree') == 'true' ? 'y' : 'n'}}"))
        #expect(!simple("a@href"))
        // `$N` inside a `##` tail must keep the general path (groups from the rule's own match).
        #expect(!simple("{{$.href##/book/(\\d+)##https://host/$1}}"))
    }

    @Test("only a rule that can touch the per-row scope asks for one")
    func rowContextGate() {
        let engine = ModernRuleEngine()
        func needs(_ rule: String) -> Bool {
            engine.splitSourceRule(rule).contains { ModernParserBridge.ruleNeedsRowContext($0) }
        }
        #expect(!needs("$.title"))
        #expect(!needs("{{$.words}} 字"))
        #expect(needs("title@js:'x'"))
        // C1: pure java.getString('$.key') expressions are now handled by SimpleField;
        // they no longer need a per-row context.
        #expect(!needs("{{java.getString('$.isFree') == 'true' ? 'y' : 'n'}}"))
        #expect(needs("<js>1</js>"))
    }

    @Test("a pure-template URL rule is evaluated in Swift without a JS round trip")
    func templateURLFieldMatchesPipeline() throws {
        // 松鹤庭沐-shaped rule: one row-independent hoisted expression + one JSONPath slot.
        // The Swift fast path must produce the same URL as the general getChapterURL pipeline.
        var source = BookSource(
            bookSourceUrl: "https://toc-timing.test#\(UUID().uuidString)",
            bookSourceName: "TOC timing template-URL"
        )
        source.ruleToc.chapterList = "$.rows"
        source.ruleToc.chapterName = "{{$.serialName}}"
        // A fixed prefix (like baseUrl here) hoisted once + a per-row JSONPath slot.
        source.ruleToc.chapterUrl = "https://host.test/chapter/{{$.serialID}}"
        let count = 10
        var items: [String] = []
        for i in 0..<count {
            items.append(#"{"serialID":\#(1000+i),"serialName":"第\#(i+1)章"}"#)
        }
        let body = #"{"rows":["# + items.joined(separator: ",") + "]}"
        let chapters = try ModernParserBridge(source: source).parseTOC(
            html: body, baseURL: "https://host.test/book/1", source: source
        )
        #expect(chapters.count == count)
        for (i, chapter) in chapters.enumerated() {
            #expect(chapter.url == "https://host.test/chapter/\(1000+i)", "row \(i)")
            #expect(chapter.title == "第\(i+1)章", "row \(i)")
        }
    }

    @Test("a hoisted baseUrl.match expression in a URL template matches the pipeline")
    func templateURLFieldHoistsBaseUrlMatch() throws {
        // 松鹤庭沐's real chapterUrl shape: a multi-line literal body whose `{{…}}` slots
        // are one row-independent JS expression reading `baseUrl` (hoisted once before the
        // loop) and one pure JSONPath read. The fast path must reproduce the JS pipeline's
        // URL — the earlier template-URL test only covered a literal prefix, so a make()
        // nil on this shape (regex content, newlines inside the rule) would stay green.
        var source = BookSource(
            bookSourceUrl: "https://toc-hoist.test#\(UUID().uuidString)",
            bookSourceName: "TOC timing hoisted-URL"
        )
        source.ruleToc.chapterList = "$.rows"
        source.ruleToc.chapterName = "$.serialName"
        source.ruleToc.chapterUrl = """
        https://host.test/be-api/read,{
        \t"BookID": "{{(baseUrl.match(/bookId=(\\d+)/)||['',''])[1]}}",
        \t"ChapterSeqNo": [{{$.serialID}}]
        }
        """
        let count = 3
        var items: [String] = []
        for i in 0..<count {
            items.append(#"{"serialID":\#(2000+i),"serialName":"第\#(i+1)章"}"#)
        }
        let body = #"{"rows":["# + items.joined(separator: ",") + "]}"
        let chapters = try ModernParserBridge(source: source).parseTOC(
            html: body,
            baseURL: "https://host.test/all-chapter?bookId=778899",
            source: source
        )
        #expect(chapters.count == count)
        for (i, chapter) in chapters.enumerated() {
            let expected = """
            https://host.test/be-api/read,{
            \t"BookID": "778899",
            \t"ChapterSeqNo": [\(2000+i)]
            }
            """
            #expect(chapter.url == expected, "row \(i): \(chapter.url)")
        }
    }

    @Test("a ## tail inside a template expression is applied by the Swift fast path")
    func simpleFieldPathWithTailMatchesPipeline() throws {
        // 松鹤庭沐's chapterName shape: a leading JS guard piece (row-dependent, keeps general
        // path for name) and a `{{$.serialName##正文卷.|正文.|VIP卷.##}}` clean-up.
        // This test isolates the pathWithTail piece alone — one template, one ##-tail slot.
        let engine = ModernRuleEngine()
        let rules = engine.splitSourceRule("{{$.serialName##正文卷.|正文.|VIP卷.##}}")
        guard let field = ModernParserBridge.SimpleField.make(rules) else {
            Issue.record("SimpleField.make returned nil for ## tail expression")
            return
        }
        let cases: [(input: String, expected: String)] = [
            ("正文卷.第一章",  "第一章"),
            ("正文.第二章",   "第二章"),
            ("VIP卷.第三章",  "第三章"),
            ("第四章",        "第四章"),   // no match → unchanged
        ]
        for c in cases {
            let row: NSDictionary = ["serialName": c.input]
            #expect(field.evaluate(row) == c.expected, "input: \(c.input)")
        }
    }

    @Test("a row-independent JS expression in a template is hoisted before the loop")
    func simpleFieldHoistsRowIndependentJS() {
        // A template whose only JS expression reads nothing of the row (no `result`, `$.`,
        // `java.`, etc.) is lifted to a constant literal piece by `SimpleField.make`. The
        // evalJS closure is called once — not once per row — before the loop.
        var callCount = 0
        let rules = ModernRuleEngine().splitSourceRule("{{baseUrl.length > 0 ? 'Y' : 'N'}} 章")
        let field = ModernParserBridge.SimpleField.make(rules) { expr in
            callCount += 1
            return "Y"
        }
        #expect(field != nil, "expected simple field for a row-independent template")
        #expect(callCount == 1, "evalJS must be called exactly once during make, not per row")
        // The literal piece baked the hoisted result in; evaluate against any row.
        let row: NSDictionary = ["title": "test"]
        #expect(field?.evaluate(row) == "Y 章")
    }

    @Test("a row-dependent JS expression (reads result/java.) is not hoisted")
    func simpleFieldDoesNotHoistRowDependentJS() {
        let engine = ModernRuleEngine()
        // `result.id` has no fast path — stays on the general pipeline.
        let rules = engine.splitSourceRule("{{result.id}}")
        let field = ModernParserBridge.SimpleField.make(rules) { _ in "X" }
        #expect(field == nil, "expected no simple field for result.id")

        // pure JSONPath — becomes a path piece, not a JS call
        let pathRules = engine.splitSourceRule("{{$.serialName}}")
        #expect(ModernParserBridge.SimpleField.make(pathRules) != nil)

        // java.getString('$.key') is now handled by C1's rowExpression piece — NOT nil.
        let javaRules = engine.splitSourceRule("{{java.getString('$.isFree') == 'true' ? 'Y' : 'N'}}")
        #expect(
            ModernParserBridge.SimpleField.make(javaRules, evalRowJS: { _ in "Y" }) != nil,
            "expected simple field for pure java.getString template (C1)"
        )
    }

    @Test("a java.getString template produces the same result as the general pipeline")
    func simpleFieldJavaGetStringMatchesPipeline() throws {
        // 松鹤庭沐's isVip shape: `{{java.getString('$.isFree') == 'true' ? 'false' : 'true'}}`.
        // The SimpleField must reproduce the value the general engine.getString path gives.
        var source = BookSource(
            bookSourceUrl: "https://toc-javaget.test#\(UUID().uuidString)",
            bookSourceName: "TOC timing java.getString"
        )
        source.ruleToc.chapterList = "$.rows"
        source.ruleToc.chapterName = "$.serialName"
        source.ruleToc.chapterUrl  = "https://host.test/{{$.serialID}}"
        source.ruleToc.isVip       = "{{java.getString('$.isFree') == 'true' ? 'false' : 'true'}}"
        var items: [String] = []
        // isFree=true → isVip should be false; isFree=false → isVip should be true
        items.append(#"{"serialID":1,"serialName":"第1章","isFree":"true"}"#)
        items.append(#"{"serialID":2,"serialName":"第2章","isFree":"false"}"#)
        let body = #"{"rows":["# + items.joined(separator: ",") + "]}"
        let chapters = try ModernParserBridge(source: source).parseTOC(
            html: body, baseURL: "https://host.test/book/1", source: source
        )
        #expect(chapters.count == 2)
        #expect(chapters[0].isVip == false, "isFree=true → isVip false")
        #expect(chapters[1].isVip == true,  "isFree=false → isVip true")
    }

    @Test("a batch script that never reads result/src does not serialise the row's Java text")
    func batchJavaTextGate() {
        let engine = ModernRuleEngine()
        func wants(_ rule: String) -> Bool {
            guard let script = ModernParserBridge.batchableJSRule(engine.splitSourceRule(rule)) else {
                return false
            }
            return ModernParserBridge.batchScriptNeedsJavaText(script)
        }
        #expect(!wants("@js:var cid='{{$.id}}'; 'x' + cid;"))
        #expect(wants("<js>'h' + result.id</js>"))
    }

    @Test("the toc.rules shape names each field's rule mode")
    func ruleModeSummary() {
        let engine = ModernRuleEngine()
        #expect(ModernParserBridge.ruleModeSummary([]) == "-")
        #expect(ModernParserBridge.ruleModeSummary(engine.splitSourceRule("$.title")) == "json")
        #expect(ModernParserBridge.ruleModeSummary(engine.splitSourceRule("a@href")) == "css")
        #expect(ModernParserBridge.ruleModeSummary(engine.splitSourceRule("<js>1</js>")) == "js")
        // A JSON step followed by a script is a JS round trip per row, whatever runs first.
        #expect(ModernParserBridge.ruleModeSummary(engine.splitSourceRule("$.a@js:1")) == "js")
    }

    @Test("Projected URL batches accept only scalar keys and preserve step strings")
    func projectedURLGate() throws {
        let engine = ModernRuleEngine()
        engine.setContent(#"{"id":"001"}"#)
        func plan(_ rule: String) -> ModernParserBridge.StepURLPlan? {
            ModernParserBridge.stepURLPlan(engine.splitSourceRule(rule))
        }
        for key in ["id", "$.id"] {
            let p = try #require(plan(key + "@js:'https://item.test/'+result"))
            for value in ["001", "[123]", "章节", "", "{\"a\":1}"] {
                #expect(p.input(["id": value]) == value)
            }
            #expect(p.input(["id": 123]) == "123")
            #expect(p.input([:]) == nil)
            #expect(p.input(["id": NSNull()]) == nil)
            #expect(p.input(["id": [1]]) == nil)
        }
        for rule in ["$.id@js:java.put('x',result)", "$.id@js:cache.get(result)",
                     "$.id@js:'{{$.title}}'+result", "$.a.id@js:result", "$.id##a##b@js:result"] {
            #expect(plan(rule) == nil)
        }
    }

    @Test("VIP accepts missing and null without relaxing URL projection")
    func vipSparseInputs() throws {
        var stats = ModernParserBridge.VIPInputStats()
        let engine = ModernRuleEngine()
        let rules = engine.splitSourceRule("$.free@js:result?false:true")
        let plan = try #require(ModernParserBridge.invertedVIPPlan(rules))
        let sparse: [NSDictionary] = [NSDictionary(), ["free": NSNull()]]
        for row in sparse {
            let input = stats.input(row, key: plan.key)
            #expect(input == "")
            #expect(plan.input(row) == nil)
        }
        let array = stats.input(["free": [1]], key: plan.key)
        let invalid = stats.input("not a dictionary", key: plan.key)
        #expect(array == nil)
        #expect(invalid == nil)
        #expect(stats.fastRows == 2)
        #expect(stats.missing == 1)
        #expect(stats.nulls == 1)
        #expect(stats.complex == 1)
        #expect(stats.fallback == 2)
    }

    @Test("VIP string inversion matches JS for scalar, missing and complex values")
    func invertedVIPParity() throws {
        let rule = "$.free@js:result?false:true"
        let engine = ModernRuleEngine()
        #expect(ModernParserBridge.invertedVIPPlan(engine.splitSourceRule(rule)) != nil)
        #expect(ModernParserBridge.invertedVIPPlan(engine.splitSourceRule("$.free@js:result?true:false")) == nil)
        let values = ["0", "false", "true", "\"0\"", "\"false\"", "\"\"", "null", "[]", "{}", ""]
        let rows = values.enumerated().map { i, value in
            let extra = value.isEmpty ? "" : ",\"free\":" + value
            return "{\"title\":\"T\(i)\",\"item_id\":\(i)\(extra)}"
        }
        let json = "{\"data\":[" + rows.joined(separator: ",") + "]}"
        func flags(_ vip: String) throws -> [Bool] {
            var source = Self.source()
            source.ruleToc.isVip = vip
            source.ruleToc.chapterUrl = "$.item_id@js:'https://item.test/'+result"
            let chapters = try ModernParserBridge(source: source).parseTOC(
                html: json, baseURL: Self.baseURL, source: source)
            return chapters.map { $0.isVip }
        }
        let fast = try flags(rule)
        let slow = try flags(rule + " /* cache.get */")
        #expect(fast.count == values.count)
        #expect(fast == slow)
    }

    @Test("Detail property walks match CSS and leave compound selectors alone")
    func detailPropertyParity() {
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let cache = JsoupDocumentCache.current
        let old = cache.detailMetrics
        defer { cache.detailMetrics = old }
        let stats = JsoupDocumentCache.DetailMetrics()
        cache.detailMetrics = stats
        let html = #"<meta property="og:title" content="A"><meta PROPERTY="OG:title" content="B"><meta data-property="og:title" content="X"><div property="og:title" content="C"></div>"#
        let fast = ModernRuleEngine(), slow = ModernRuleEngine()
        fast.detailIDWalk = true
        fast.setContent(html)
        slow.setContent(html)
        let rule = #"[property="og:title"]@content"#
        let result = fast.getString(ruleStr: rule)
        #expect(result == slow.getString(ruleStr: rule))
        #expect(result.contains("A"))
        #expect(!result.contains("X"))
        #expect(stats.propertyCount == 1)
        let compound = "meta" + rule
        let reference = slow.getString(ruleStr: compound)
        #expect(fast.getString(ruleStr: compound) == reference)
        #expect(stats.propertyCount == 1)
    }

    @Test("Parse trace keeps the thread token across scopes and distinguishes bridges")
    func parseContextTokens() throws {
        let source = Self.source()
        let bridge = ModernParserBridge(source: source)
        let scope = JsoupDocumentCache.beginParse()
        let trace = bridge.parseContextTrace
        _ = scope.end()
        #expect(bridge.parseContextTrace == trace)
        let first = trace.split(separator: " ")
        let other = ModernParserBridge(source: source).parseContextTrace.split(separator: " ")
        try #require(first.count == 2 && other.count == 2)
        #expect(first[0].hasPrefix("threadToken="))
        #expect(first[1].hasPrefix("bridgeToken="))
        #expect(first[0] == other[0])
        #expect(first[1] != other[1])
    }

    @Test("Property head keeps full-page results and the original TOC input")
    func propertyHeadParity() throws {
        var source = Self.source()
        let title = #"[property="og:title"]@content"#
        source.ruleBookInfo.name = title
        source.ruleBookInfo.kind = #"[property="og:a"]@content&&[property="og:b"]@content"#
        let head = #"<!DOCTYPE html><html><head><title>书</title><meta PROPERTY='og:title' content='A &amp; B'><meta property='og:a' content='甲'><meta property='og:b' content='乙'></head>"#
        let html = head + "<body>" + String(repeating: "x", count: 262144) + "</body></html>"
        let metrics = JsoupDocumentCache.DetailMetrics()
        let input = metrics.propertyInput(html, source: source)
        #expect(input == head)
        let url = "https://toc-timing.test/book"
        let result = try ModernParserBridge(source: source).parseBookInfo(html: html, bookUrl: url, baseURL: url, source: source)
        #expect(result.name == "A & B")
        #expect(result.kind == "甲,乙")
        #expect(result.tocHtml == html)
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let cache = JsoupDocumentCache.current
        let old = cache.detailMetrics
        defer { cache.detailMetrics = old }
        cache.detailMetrics = metrics
        let first = try cache.document(for: input, baseURL: url)
        let second = try cache.document(for: input, baseURL: url)
        #expect(first === second)
        #expect(metrics.summary.contains("propertyPlan=head"))
        let full = ModernRuleEngine()
        full.setContent(html, baseUrl: url)
        #expect(full.getString(ruleStr: title) == result.name)
        #expect(full.getStringList(ruleStr: source.ruleBookInfo.kind).joined(separator: ",") == result.kind)
    }

    @Test("Quoted description breaks preserve full-page fields and reuse one head DOM")
    func propertyHeadBreakParity() throws {
        var source = Self.source()
        source.ruleBookInfo.name = #"[property="og:title"]@content"#
        source.ruleBookInfo.author = #"[property="og:author"]@content"#
        source.ruleBookInfo.kind = #"[property="og:category"]@content"#
        source.ruleBookInfo.coverUrl = #"[property="og:image"]@content"#
        source.ruleBookInfo.intro = #"[property="og:description"]@content"#
        let intro = "甲<br/><br/>乙<BR>丙<Br />丁<br>戊"
        let head = """
        <!DOCTYPE html><html><head>
        <meta charset="utf-8"><title>书名</title>
        <meta property="og:title" content="书名" />
        <meta property="og:description" content="\(intro)" />
        <meta property="og:author" content="作者" />
        <meta property="og:category" content="玄幻" />
        <meta property="og:image" content="/cover.jpg" />
        <link rel="stylesheet" href="/main.css" />
        <script src="/main.js"></script>
        <script>if(isMobileBrowser()){document.location.href='/m/';}</script>
        </head>
        """
        let html = head + "\r\n<body>" + String(repeating: "<a>章</a>", count: 30000) + "</body></html>"
        let url = "https://toc-timing.test/book"
        let result = try ModernParserBridge(source: source).parseBookInfo(html: html, bookUrl: url, baseURL: url, source: source)
        #expect(result.tocHtml == html)
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let cache = JsoupDocumentCache.current
        let previous = cache.detailMetrics
        defer { cache.detailMetrics = previous }
        let full = ModernRuleEngine()
        full.setContent(html, baseUrl: url)
        #expect(result.name == full.getString(ruleStr: source.ruleBookInfo.name))
        #expect(result.author == full.getString(ruleStr: source.ruleBookInfo.author))
        #expect(result.kind == full.getStringList(ruleStr: source.ruleBookInfo.kind).joined(separator: ","))
        #expect(result.coverUrl == full.getOptionalURL(ruleStr: source.ruleBookInfo.coverUrl))
        #expect(result.intro == full.getString(ruleStr: source.ruleBookInfo.intro))
        let metrics = JsoupDocumentCache.DetailMetrics()
        cache.detailMetrics = metrics
        let input = metrics.propertyInput(html, source: source)
        #expect(input == head)
        let fast = ModernRuleEngine()
        fast.detailIDWalk = true
        fast.setContent(input, baseUrl: url)
        #expect(fast.getString(ruleStr: source.ruleBookInfo.intro) == result.intro)
        #expect(fast.getString(ruleStr: source.ruleBookInfo.name) == result.name)
        #expect(metrics.builds == 1)
        #expect(metrics.hits >= 1)
        #expect(metrics.summary.contains("propertyPlan=head"))
    }

    @Test("Quoted break allowance rejects malformed breaks and other markup")
    func propertyHeadBreakGuards() {
        var source = Self.source()
        source.ruleBookInfo.name = #"[property="og:title"]@content"#
        let tail = "</head><body>" + String(repeating: "x", count: 262144)
        let start = "<head><meta property='og:title' content='A<br/>"
        for suffix in ["<br'>", "<br  />'>", "<br id=x>'>", "</head><body>'>",
                       "<script>x</script>'>", "<div>'>", "\u{0}'>", "unclosed>"] {
            let html = start + suffix + tail
            #expect(JsoupDocumentCache.DetailMetrics().propertyInput(html, source: source) == html)
        }
    }

    private static func numberedRows() -> String {
        let row = "<dd><a href='/book/12.html'>第十二章 风起</a></dd>\n"
        return String(repeating: row, count: 5400) + "<dd><a href=\"13.html\">第3卷 第5105章 归来</a></dd>"
    }

    @Test("Numbered chapter pruning preserves six ID reads, footer and original TOC")
    func detailIDRowParity() throws {
        var source = Self.source()
        source.ruleBookInfo.name = "id.details@tag.h1.0@text##免费阅读"
        source.ruleBookInfo.author = "id.details@tag.p.0@text##作者："
        source.ruleBookInfo.kind = "id.details@tag.p.2@text"
        source.ruleBookInfo.lastChapter = "id.details@tag.p.3@a@text"
        source.ruleBookInfo.intro = "id.desc@text"
        source.ruleBookInfo.coverUrl = "id.pic@tag.img@src"
        let prefix = """
        <html><body><div id='pic'><img src='/cover.jpg'></div>
        <div id='details'><h1>书名免费阅读</h1><p>作者：甲</p><p>收藏</p>
        <p>更新时间<p>最新：<a href='/13'>末章</a></p><div id='desc'>一<br>二</div></div>
        <div id='chapters'><dl><dt>正文</dt>
        """
        let suffix = "</dl></div><div>页尾</div></body></html>"
        let html = prefix + Self.numberedRows() + suffix
        let stats = JsoupDocumentCache.DetailMetrics()
        #expect(stats.detailInput(html, source: source) == prefix + suffix)
        let url = "https://toc-timing.test/book"
        let result = try ModernParserBridge(source: source).parseBookInfo(html: html, bookUrl: url, baseURL: url, source: source)
        #expect(result.tocHtml == html)
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let full = ModernRuleEngine()
        full.setContent(html, baseUrl: url)
        let r = source.ruleBookInfo
        #expect(result.name == full.getString(ruleStr: r.name))
        #expect(result.author == full.getString(ruleStr: r.author))
        #expect(result.kind == full.getStringList(ruleStr: r.kind).joined(separator: ","))
        #expect(result.lastChapter == full.getString(ruleStr: r.lastChapter))
        #expect(result.intro == full.getString(ruleStr: r.intro))
        #expect(result.coverUrl == full.getOptionalURL(ruleStr: r.coverUrl))
    }

    @Test("Mixed chapters, unsafe ancestors, duplicate IDs and scripts keep full detail input")
    func detailIDRowGuards() {
        var source = Self.source()
        source.ruleBookInfo.name = "id.data@text"
        let rows = Self.numberedRows()
        let target = "<div id='data'>书名</div>"
        let list = "<dl><dt>正文</dt>" + rows
        for html in [target + list + "<dd><a href='x'>推荐</a></dd></dl>",
                     target + list + "<dd><a href='x'>第1章<b>其他</b></a></dd></dl>",
                     target + list + "<script>x</script></dl>",
                     target + target + list + "</dl>",
                     "<div id='data'>" + list + "</dl></div>",
                     target + "<!--" + list + "</dl>-->",
                     target + "<script>" + list + "</dl></script>"] {
            let actual = JsoupDocumentCache.DetailMetrics().detailInput(html, source: source)
            #expect(actual == html)
        }
        let page = target + list + "</dl>"
        source.ruleBookInfo.intro = "@js:result"
        #expect(JsoupDocumentCache.DetailMetrics().detailInput(page, source: source) == page)
    }

    @Test("Property head rejects ambiguous markup, tail matches and dynamic rules")
    func propertyHeadGuards() {
        var source = Self.source()
        source.ruleBookInfo.name = #"[property="og:title"]@content"#
        let head = "<head><meta property='og:title' content='A'></head><body>"
        let pad = String(repeating: "x", count: 262144)
        for page in [head + pad + "<div ProPerty='og:title'>", head + pad + "<BASE href='/'>",
                     "<!--" + head + pad, "<head><script>" + head + pad,
                     "<head><meta content='</head><body>'></head><body>" + pad, head] {
            #expect(JsoupDocumentCache.DetailMetrics().propertyInput(page, source: source) == page)
        }
        let page = head + pad
        source.ruleBookInfo.author = "id.author@text"
        #expect(JsoupDocumentCache.DetailMetrics().propertyInput(page, source: source) == page)
        source.ruleBookInfo.author = ""
        source.ruleBookInfo.initScript = "@js:result"
        #expect(JsoupDocumentCache.DetailMetrics().propertyInput(page, source: source) == page)
    }

    @Test("Detail byte candidates preserve selection and report duplicates without values")
    func detailRangeCandidates() throws {
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let cache = JsoupDocumentCache.current
        let old = cache.detailMetrics
        defer { cache.detailMetrics = old }
        let metrics = JsoupDocumentCache.DetailMetrics()
        cache.detailMetrics = metrics
        let head = "<head><meta PROPERTY='og:title' content='书'></HEAD>"
        let html = head + "<body><p id = 'privateID'>ABC</p><!-- ID=privateID property='other' -->"
            + String(repeating: " ", count: 262144) + "</body>"
        let engine = ModernRuleEngine()
        engine.detailIDWalk = true
        engine.setContent(html)
        #expect(engine.getString(ruleStr: "id.privateID@text") == "ABC")
        let summary = metrics.summary
        #expect(summary.contains("headEndByte=\(head.utf8.count) bodyStartByte=\(head.utf8.count)"))
        #expect(summary.contains("propertyCandidates=2 propertyTailCandidates=1"))
        #expect(summary.contains("idTargets=1 idSeen=1 idCandidates=2"))
        #expect(summary.contains("idDuplicates=1"))
        #expect(!summary.contains("privateID"))
        #expect(metrics.summary == summary)
    }

    @Test("Detail range scan skips small pages and multiple builds")
    func detailRangeLimits() {
        for size in [100, 262144] {
            let metrics = JsoupDocumentCache.DetailMetrics()
            let html = String(repeating: " ", count: size)
            metrics.record("miss", html: html, base: "", start: 0, parseStart: 0)
            metrics.propertyCount = 1
            if size == 262144 {
                metrics.record("miss", html: html, base: "other", start: 0, parseStart: 0)
            }
            #expect(!metrics.summary.contains("rangeScanCpu="))
        }
    }

    @Test("Detail metrics separate builds, hits and bypasses and match TOC parser input")
    func detailDOMMetrics() throws {
        let scope = JsoupDocumentCache.beginParse()
        defer { _ = scope.end() }
        let cache = JsoupDocumentCache.current
        let previous = cache.detailMetrics
        defer { cache.detailMetrics = previous }
        let metrics = JsoupDocumentCache.DetailMetrics()
        cache.detailMetrics = metrics
        let html = "<div id='info'>ABC</div>" + String(repeating: " ", count: 4200) + UUID().uuidString
        let engine = ModernRuleEngine()
        engine.detailIDWalk = true
        engine.setContent(html)
        for _ in 0..<2 {
            let value = engine.getString(ruleStr: "id.info@text")
            #expect(value == "ABC")
        }
        #expect(metrics.idCount == 2)
        #expect(metrics.builds == 1)
        #expect(metrics.misses == 1)
        #expect(metrics.hits == 1)
        let page = JsoupDocumentCache.DetailMetrics.page(html, base: "")
        #expect(metrics.summary.contains(page))
        #expect(page != JsoupDocumentCache.DetailMetrics.page(html, base: "other"))
        #expect(page != JsoupDocumentCache.DetailMetrics.page(html + "!", base: ""))
        engine.setContent("<div id='info'>B</div>")
        _ = engine.getString(ruleStr: "id.info@text")
        #expect(metrics.bypasses == 1)
        #expect(metrics.builds == 2)
        cache.detailMetrics = nil
        engine.setContent(html)
        let (_, log) = engine.measuredTOCElements(ruleStr: "id.info")
        #expect(log.contains(page))
        #expect(metrics.hits == 1)
    }

    @Test("Detail ID reads preserve duplicate order, indexes and case")
    func detailIDParity() {
        let html = "<div data-id='info'>X</div><div ID='info'><h1>A</h1></div><div id='Info'>Y</div><div id='info'><h1>B</h1></div>"
        let fast = ModernRuleEngine()
        fast.detailIDWalk = true
        let slow = ModernRuleEngine()
        fast.setContent(html)
        slow.setContent(html)
        for rule in ["id.info@tag.h1.0@text", "id.info.1@text", "id.Info@text", "id.missing@text"] {
            let expected = slow.getString(ruleStr: rule)
            #expect(fast.getString(ruleStr: rule) == expected)
        }
        #expect(fast.getString(ruleStr: "id.info.1@text") == "B")
    }

    @Test("Projected URLs match forced per-row execution across batches, POST options and VIP")
    func projectedURLParity() throws {
        func urls(_ json: String, _ rule: String, vip: Bool = false) throws -> [String] {
            var source = Self.source()
            source.ruleToc.chapterUrl = rule
            if vip { source.ruleToc.isVip = "$.free@js:result?false:true" }
            let chapters = try ModernParserBridge(source: source).parseTOC(
                html: json, baseURL: Self.baseURL, source: source
            )
            return chapters.map { "\($0.isVip)|\($0.url)" }
        }
        let post = #"item_id@js:let body=JSON.stringify([result]); '/read,'+JSON.stringify({method:'POST',body:body})"#
        let link = "$.item_id@js:'https://item.test/'+typeof result+'/'+encodeURIComponent(String(result))"
        let special = #"{"data":[{"title":"甲","item_id":"[123]","free":true},{"title":"乙","item_id":"001","free":false},{"title":"丙","item_id":"章节","free":true}]}"#
        let throwing = "$.item_id@js:if (result === '001') { throw new Error('bad row'); } 'https://item.test/'+encodeURIComponent(result)"
        let recovered = try urls(special, throwing)
        let reference = try urls(special, throwing + " /* cache.get */")
        #expect(recovered == reference)
        let missing = #"{"data":[{"title":"甲","item_id":7},{"title":"乙"},{"title":"丙","item_id":null}]}"#
        for (json, rule, count) in [(Self.catalog(chapters: 415), post, 415), (special, link, 3), (missing, link, 3)] {
            let fast = try urls(json, rule, vip: rule == link)
            // An inert comment triggers the existing batch exclusion without changing the script.
            let slow = try urls(json, rule + " /* cache.get */", vip: rule == link)
            #expect(fast.count == count)
            #expect(fast == slow)
        }
    }

    @Test("a batched JS URL rule yields the same chapter URLs as the per-row path")
    func batchedURLMatchesPerRow() throws {
        let source = Self.source()
        // The fixture's URL rule is the shape the batch admits: one plain JS step.
        let engine = ModernRuleEngine()
        #expect(ModernParserBridge.batchableJSRule(engine.splitSourceRule(source.ruleToc.chapterUrl)) != nil)
        // 450 rows spans more than one 200-row batch.
        let count = 450
        let chapters = try ModernParserBridge(source: source).parseTOC(
            html: Self.catalog(chapters: count), baseURL: Self.baseURL, source: source
        )
        #expect(chapters.count == count)
        for (index, chapter) in chapters.enumerated() {
            let payload = "\(17059456960000 + index)/af0482534f7ac33b002fb03a0951f43c"
            let expected = "data:;base64," + Data(payload.utf8).base64EncodedString() + #",{"type":"qm"}"#
            #expect(chapter.url == expected, "row \(index)")
        }
    }

    @Test("a JS URL script that throws on one row falls back to the per-row path")
    func throwingRowFallsBack() throws {
        var source = Self.source()
        source.ruleToc.chapterUrl = """
        <js>
        if (String(result.item_id).endsWith('7')) { throw new Error('bad row'); }
        'https://item.test/' + result.item_id;
        </js>
        """
        let count = 450
        let chapters = try ModernParserBridge(source: source).parseTOC(
            html: Self.catalog(chapters: count), baseURL: Self.baseURL, source: source
        )
        #expect(chapters.count == count)
        for index in 0..<count {
            let id = 17059456960000 + index
            let expected = id % 10 == 7 ? Self.baseURL : "https://item.test/\(id)"
            #expect(chapters[index].url == expected, "row \(index)")
        }
    }

    @Test("only plain JS steps with no writes or network are batched")
    func batchableGate() {
        let engine = ModernRuleEngine()
        func gate(_ rule: String) -> String? {
            ModernParserBridge.batchableJSRule(engine.splitSourceRule(rule))?.script
        }
        #expect(gate("<js>'x'</js>") != nil)
        #expect(gate("a@href") == nil) // not JS
        #expect(gate("$.a@js:'x'") == nil) // two steps
        #expect(gate("<js>java.put('k','v'); 'x'</js>") == nil)
        #expect(gate("<js>java.ajax('https://item.test/1')</js>") == nil)
        #expect(gate("<js>java.setContent('x'); 'y'</js>") == nil)
        #expect(gate("<js>java.getString('a@href')</js>") == nil)
        #expect(gate("<js>'a##b'</js>") == nil) // a `##` tail is cut by makeUpRule
        // Templates: only simple JSONPath reads of the row are resolved in a batch, and the
        // script is rewritten so its text no longer differs per row.
        let templated = gate("@js:var cid='{{$.id}}'; 'x' + cid;")
        #expect(templated?.contains("__yueduBatchTpl(0)") == true)
        #expect(templated?.contains("{{") == false)
        #expect(gate("@js:var cid='{{$..id}}'; 'x';") == nil) // deep scan
        #expect(gate("@js:var cid='{{$.a[?(x)]}}'; 'x';") == nil) // filter
        #expect(gate("@js:var cid='{{java.base64Encode(\"1\")}}'; 'x';") == nil) // JS expression
        #expect(gate("@js:var cid='{{$.id}}'; `y{{$.id}}`;") == nil) // template literal
        #expect(gate("@js:/* {{$.id}} */ 'x';") == nil) // template in a comment
    }

    @Test("SimpleDOMField handles common DOM selectors and ## cleanup tails")
    func simpleDOMFieldGateAndParity() {
        let engine = ModernRuleEngine()
        func domField(_ rule: String) -> ModernParserBridge.SimpleDOMField? {
            ModernParserBridge.SimpleDOMField.make(engine.splitSourceRule(rule))
        }
        // Supported forms from the 287-source catalog
        for rule in [
            "text", "href", "a@text", "a@href", "tag.a@text", "tag.a.1@href",
            "@css:a@title", "dd > a@text", "span.col-title@a@text", "class.w33p@tag.span@text",
            "@text", "@href", "value",
            "text##正文卷.|正文.|VIP卷.|默认卷.|卷_|VIP章节.|免费章节.|章节目录.|最新章节.",
            "href##$##,{'webView': true}"
        ] {
            #expect(domField(rule) != nil, "expected SimpleDOMField for \(rule)")
        }
        // Rejected forms stay on general path
        for rule in [
            "$.title", "a@href@js:'x'", "a@text||b@text", "a@href&&b@href",
            "href##/book/(\\d+)##https://host/$1", "a@text@put:{k:v}"
        ] {
            #expect(domField(rule) == nil, "expected rejection for \(rule)")
        }

        // End-to-end parity against engine.getString on an HTML row
        let html = "<ul><li><a href=\"/ch/1.html\" title=\"第一章\">正文卷.第一章 开始</a></li><li><a href=\"/ch/2.html\">第二章</a></li></ul>"
        engine.setContent(html, baseUrl: "https://item.test")
        let list = engine.getElements(ruleStr: "li")
        guard !list.isEmpty,
              let first = list.first as? RuleHTMLElement else {
            Issue.record("expected RuleHTMLElement row")
            return
        }
        let checkRules = [
            "a@text", "a@href", "tag.a@text", "@css:a@title",
            "a@text##正文卷.|正文."
        ]
        engine.setElementContent(first)
        for rule in checkRules {
            let parsed = engine.splitSourceRule(rule)
            guard let field = ModernParserBridge.SimpleDOMField.make(parsed) else {
                Issue.record("missing SimpleDOMField for \(rule)")
                continue
            }
            #expect(field.evaluate(first) == engine.getString(ruleList: parsed), "\(rule)")
        }
    }

    @Test("HTML limits count graphemes, not UTF-8 bytes")
    func htmlCharacterLimits() throws {
        for text in ["ABC", "章回录", "👩‍💻e\u{301}章"] {
            for limit in 0...4 {
                #expect(text.limitedHTML(maxCharacters: limit) == String(text.prefix(limit)))
            }
        }
        let cache = JsoupDocumentCache()
        let short = String(repeating: "章", count: 4095)
        let page = short + "👩‍💻"
        let small = try cache.lookup(for: short, baseURL: "")
        let first = try cache.lookup(for: page, baseURL: "")
        let second = try cache.lookup(for: page, baseURL: "")
        #expect(small.status == "bypass")
        #expect(first.status == "miss")
        #expect(second.status == "hit")
        #expect(first.document === second.document)
    }

    @Test("Dedicated ID walk preserves Unicode, duplicates and case")
    func dedicatedIDParity() {
        let engine = ModernRuleEngine()
        engine.setContent("<div id='目录A'>甲</div><div id='目录a'>乙</div><div id='目录A'>丙</div><div id=''></div><div></div>")
        let (rows, log) = engine.measuredTOCElements(ruleStr: "id.目录A")
        let reference = engine.getElements(ruleStr: "id.目录A")
        let fast = rows.compactMap { ($0 as? RuleHTMLElement)?.outerHTML }
        let slow = reference.compactMap { ($0 as? RuleHTMLElement)?.outerHTML }
        #expect(fast.count == 2)
        #expect(fast == slow)
        #expect(log.contains("idRead=lazyGuard"))
    }

    @Test("ID guard skips unrelated keys and preserves nested matches and attributes")
    func lazyIDGuardParity() {
        let engine = ModernRuleEngine()
        engine.setContent("<section data-id='list'><a href='/1' title='list'>甲</a><div class='x' ID='list'><a href='/2'>乙</a></div><p id='list'>丙</p></section>")
        let (rows, log) = engine.measuredTOCElements(ruleStr: "id.list")
        let fast = rows.compactMap { ($0 as? RuleHTMLElement)?.outerHTML }
        let slow = engine.getElements(ruleStr: "id.list").compactMap { ($0 as? RuleHTMLElement)?.outerHTML }
        #expect(fast.count == 2)
        #expect(fast == slow)
        #expect(log.contains("idVisited="))
        #expect(log.contains("idLazyMiss="))
        #expect(log.contains("idFallback="))
    }

    @Test("Prepared title cleanup preserves paired reads and caps CPU sampling")
    func preparedTitleCleanup() throws {
        let engine = ModernRuleEngine()
        engine.setContent("<ul><li><a href='/1'>正文卷.第一章【求票】</a></li><li><a>第二章</a></li></ul>")
        let items = engine.getElements(ruleStr: "li").compactMap { $0 as? RuleHTMLElement }
        let first = try #require(items.first)
        let last = try #require(items.last)
        typealias Field = ModernParserBridge.SimpleDOMField
        let pattern = #"正文卷.|正文.|VIP卷.|默认卷.|卷_|VIP章节.|免费章节.|章节目录.|最新章节.|[\(（【].*?[求更票谢乐发订合补加架字修Kk].*?[】）\)]"#
        let field = try #require(Field.make(engine.splitSourceRule("a@text##" + pattern)))
        let url = try #require(Field.make(engine.splitSourceRule("a@href")))
        let stats = try #require(field.makeTitleStats())
        let pair = field.evaluatePair(first, with: url, stats: stats)
        #expect(pair.0 == "第一章")
        #expect(pair.1 == "/1")
        for _ in 0..<256 { _ = field.evaluate(last, stats: stats) }
        #expect(stats.rows == 257)
        #expect(stats.changed == 1)
        #expect(stats.samples == 256)
        #expect(field.evaluate(last) == "第二章")
        let only = try #require(Field.make(engine.splitSourceRule("a@text##第一章##甲###")))
        #expect(only.evaluate(first) == "甲")
        #expect(only.evaluate(last).isEmpty)
        for firstOnly in [true, false] {
            let fallback = RegexReplacer.applyPrepared(nil, result: "a[b", pattern: "[", replacement: "X", replaceFirst: firstOnly)
            #expect(fallback == (firstOnly ? "X" : "aXb"))
        }
    }

    @Test("TOC walks preserve duplicate IDs, class tokens, order and per-parent filters")
    func tocWalkParity() {
        let html = """
        <section id='list' class='X float-list'><ul><li>A</li><li>B</li></ul>
        <section id='list' class='float-list other'><ul><li>C</li><li>D</li></ul></section></section>
        <section id='List' class='float-list-extra'><ul><li>E</li></ul></section>
        """
        func values(_ items: [Any]) -> [String] {
            items.compactMap { ($0 as? RuleHTMLElement)?.outerHTML }
        }
        for rule in ["id.list", "id.list@tag.li", "id.list@id.list", ".float-list@li",
                     "class.float-list@tag.li.0", "class.float-list@tag.li[-1]", ".float-list.other@li",
                     "id.list@ul@li", "id.missing@li", "class.x"] {
            let engine = ModernRuleEngine()
            engine.setContent(html)
            let (fast, trace) = engine.measuredTOCElements(ruleStr: rule)
            let slow = engine.getElements(ruleStr: rule)
            #expect(values(fast) == values(slow), "\(rule)")
            if rule == "id.list" {
                #expect(fast.count == 2)
                #expect(trace.contains("stepMode=idWalk"))
            }
            if rule == ".float-list@li" {
                #expect(fast.count == 6)
                #expect(trace.contains("stepMode=classWalk"))
                #expect(trace.contains("stepIn=2 stepOut=6"))
            }
            if rule == ".float-list.other@li" { #expect(!trace.contains("classWalk")) }
        }
    }

    @Test("TOC selection retains ancestors after the parser releases its page")
    func tocSelectionLifetime() throws {
        func selectRows() -> ([Any], String) {
            let engine = ModernRuleEngine()
            engine.setContent("<ul><li>甲</li><li>乙</li></ul>")
            return engine.measuredTOCElements(ruleStr: "li")
        }
        let (rows, metrics) = selectRows()
        #expect(rows.count == 2)
        #expect(metrics.contains("domCache=bypass"))
        #expect(metrics.contains("nodes=2"))
        for key in ["prepCpu", "domCpu", "selectCpu", "wrapCpu"] {
            #expect(metrics.contains(key + "="))
        }
        for item in rows {
            let row = try #require(item as? RuleHTMLElement)
            #expect(row.element.parent() != nil)
            let single = RuleHTMLElement(row.element)
            #expect(row.outerHTML == single.outerHTML)
        }
    }

    @Test("Bare createdate matches the general path; nested attributes fall back")
    func tocCreatedateParity() throws {
        let engine = ModernRuleEngine()
        engine.setContent("<ul><li createdate=' 2026-01-02 '>甲</li><li createdate=' '>乙</li><li>丙</li></ul>")
        let rows = engine.getElements(ruleStr: "li")
        #expect(rows.count == 3)
        let rules = engine.splitSourceRule("createdate")
        let field = try #require(ModernParserBridge.SimpleDOMField.make(rules))
        for (item, expected) in zip(rows, ["2026-01-02", "", ""]) {
            let row = try #require(item as? RuleHTMLElement)
            engine.setElementContent(row)
            #expect(field.evaluate(row) == expected)
            #expect(field.evaluate(row) == engine.getString(ruleList: rules))
        }
        let nested = engine.splitSourceRule("a@createdate")
        #expect(ModernParserBridge.SimpleDOMField.make(nested) == nil)
    }

    private static func datedSource() -> BookSource {
        var source = Self.source()
        source.ruleToc.chapterList = ".rows@li"
        source.ruleToc.chapterName = "a@text"
        source.ruleToc.chapterUrl = "a@href"
        source.ruleToc.updateTime = "createdate"
        return source
    }

    private static func datedRow(_ title: String, minute: String = "01") -> String {
        "<li class=\"\" id=\"chapter7\" createdate=\"2026-01-02 13:\(minute)\">\n"
            + "<a href=\"https://host.test/book/1.html\" class=\"name\">\(title)</a></li>\n"
    }

    private static func datedPage(_ last: String) -> String {
        "<ul class=\"rows full\">" + String(repeating: datedRow("序章 "), count: 600) + last + "</ul>"
    }

    private static func compareDated(_ source: BookSource, last: String, expected: String) throws {
        let page = datedPage(last)
        let base = "https://host.test/"
        var reason = "off"
        let plan = ModernParserBridge.plainTOCElements(page, source: source, base: base, reason: &reason)
        #expect(reason == "liLinks")
        #expect(plan?.count == 601)
        #expect(plan?.last is ModernParserBridge.PlainTOCLink)
        var control = source
        control.ruleToc.nextTocUrl = "tag.next@href"
        let actual = try ModernParserBridge(source: source).parseTOC(html: page, baseURL: base, source: source)
        let original = try ModernParserBridge(source: control).parseTOC(html: page, baseURL: base, source: control)
        #expect(actual.count == 601)
        #expect(actual.map(\.title) == original.map(\.title))
        #expect(actual.map(\.url) == original.map(\.url))
        #expect(actual.map(\.updateTime) == original.map(\.updateTime))
        #expect(actual.last?.title == expected)
        #expect(actual.last?.updateTime == "2026-01-02 13:59")
    }

    @Test("Dated li links preserve duplicate URLs, order and row timestamps")
    func plainLILinkParity() throws {
        try Self.compareDated(Self.datedSource(), last: Self.datedRow("番外", minute: "59"), expected: "番外")
    }

    @Test("Dated li titles trim before regex cleanup and preserve chapter gaps")
    func plainLITitleParity() throws {
        var source = Self.datedSource()
        source.ruleToc.chapterName = "a@text##（完结）$"
        try Self.compareDated(source, last: Self.datedRow("第7206章 婚礼（完结） ", minute: "59"), expected: "第7206章 婚礼")
    }

    @Test("Dated li rejects late unsafe markup, mixed rows and extra rules")
    func plainLILinkFallback() {
        var source = Self.datedSource()
        for tail in [Self.datedRow("<b>后记</b>"), Self.datedRow("A&amp;B"), "<li>广告</li>", "<div>下一卷</div>"] {
            var reason = "off"
            let plan = ModernParserBridge.plainTOCElements(Self.datedPage(tail), source: source, base: "", reason: &reason)
            #expect(plan == nil)
        }
        source.ruleToc.updateTime = "a@createdate"
        var reason = "off"
        let plan = ModernParserBridge.plainTOCElements(Self.datedPage(Self.datedRow("后记")), source: source, base: "", reason: &reason)
        #expect(plan == nil)
    }

    private static func plainSource(_ css: Bool) -> BookSource {
        var source = Self.source()
        source.ruleToc.chapterList = css ? "@css:#books dd a" : "id.books@tag.dd"
        source.ruleToc.chapterName = css ? "text" : "tag.a@text"
        source.ruleToc.chapterUrl = css ? "href" : "tag.a@href"
        return source
    }

    @Test("Plain dd links match full DOM in order including prefaces, duplicate URLs and grouped lists")
    func plainLinkParity() throws {
        let base = "https://host.test/book/"
        for css in [false, true] {
            let source = Self.plainSource(css)
            let group = css ? "<dt>最新</dt><dd><a href='/1'>最新</a></dd>" : ""
            let row = css ? "<dd> <a style=\"\" href=\"/1\">番外 完结</a></dd>" : "<dd><a href='1.html'>序章 </a></dd>"
            let html = "<div id='books'><dl>" + group + "<dt>正文</dt>" + String(repeating: row, count: 2000)
                + "<dd><a href='../last'>后记</a></dd></dl></div>"
            var reason = "off"
            let plan = ModernParserBridge.plainTOCElements(html, source: source, base: base, reason: &reason)
            #expect(reason == "ddLinks")
            #expect(plan?.count == (css ? 2002 : 2001))
            #expect(plan?.last is ModernParserBridge.PlainTOCLink)
            let actual = try ModernParserBridge(source: source).parseTOC(html: html, baseURL: base, source: source)
            var control = source
            // parseTOC doesn't follow links. A next-page rule forces the full DOM plan.
            control.ruleToc.nextTocUrl = "tag.next@href"
            let original = try ModernParserBridge(source: control).parseTOC(html: html, baseURL: base, source: control)
            #expect(actual.map(\.title) == original.map(\.title))
            #expect(actual.map(\.url) == original.map(\.url))
            #expect(actual.last?.title == "后记")
        }
    }

    @Test("Unsafe late rows and extra rules disable the whole dd link plan")
    func plainLinkFallback() {
        let prefix = "<div id='books'><dl><dt>正文</dt>" + String(repeating: "<dd><a href='/1'>序章</a></dd>", count: 2300)
        let suffix = "</dl></div>"
        var source = Self.plainSource(false)
        var reason = "off"
        for bad in ["<dd><a href='/2'>A &amp; B</a></dd>", "<dd><a href='/2'><b>后记</b></a></dd>",
                    "<dd>无链接</dd>", "<script>x</script>", "<dd><a href='/2'>a  b</a></dd>"] {
            let page = prefix + bad + suffix
            let result = ModernParserBridge.plainTOCElements(page, source: source, base: "", reason: &reason)
            #expect(result == nil)
        }
        source.ruleToc.isVip = "class.vip@text"
        let result = ModernParserBridge.plainTOCElements(prefix + suffix, source: source, base: "", reason: &reason)
        #expect(result == nil)
        #expect(reason == "rules")
    }

    @Test("Singleton DOM reads preserve whitespace, attributes and nested text")
    func singleDOMParity() throws {
        let engine = ModernRuleEngine()
        engine.setContent("<div><a href='/a'> 甲 &amp; <span>乙</span> </a></div>")
        let node = try #require(engine.getElements(ruleStr: "tag.a").first as? RuleHTMLElement)
        for attr in ["text", "ownText", "href", "missing"] {
            let direct = node.evaluateFastDOM(steps: [], attr: attr)
            let expected: String
            if attr == "text" { expected = try node.element.text() }
            else if attr == "ownText" { expected = node.element.ownText() }
            else { expected = try node.element.attr(attr) }
            #expect(direct == expected)
        }
    }

    @Test("Shared TOC selection preserves cleanup, multiple matches and empty rows")
    func sharedTOCSelection() throws {
        let engine = ModernRuleEngine()
        engine.setContent("<ul><li><a target='1' href='/1'>卷甲</a><a href='/2'>乙</a></li><li>空</li></ul>", baseUrl: "https://item.test")
        typealias Field = ModernParserBridge.SimpleDOMField
        let title = try #require(Field.make(engine.splitSourceRule("a@text##卷")))
        let url = try #require(Field.make(engine.splitSourceRule("a@href")))
        let rules = engine.splitSourceRule("a@target")
        let flag = try #require(ModernParserBridge.flagPlan(rules, json: false, dom: true, enabled: true).dom)
        #expect(title.sharesSelection(with: url))
        #expect(!title.sharesSelection(with: Field.make(engine.splitSourceRule("p@text"))))
        let rows = engine.getElements(ruleStr: "li")
        #expect(rows.count == 2)
        for item in rows {
            let node = try #require(item as? RuleHTMLElement)
            engine.setElementContent(node)
            let pair = title.evaluatePair(node, with: url)
            #expect(pair.0 == title.evaluate(node))
            #expect(pair.1 == url.evaluate(node))
            #expect(flag.evaluate(node) == engine.getString(ruleList: rules))
        }
    }

    @Test("TOC volume and pay accept JSON keys but not JS")
    func tocFlagPlans() {
        let engine = ModernRuleEngine()
        let row: NSDictionary = ["volume": "1", "P": "0"]
        for key in ["volume", "P"] {
            let plan = ModernParserBridge.flagPlan(engine.splitSourceRule(key), json: true, dom: false, enabled: true)
            #expect(plan.json?.evaluate(row) == (row[key] as? String))
        }
        let js = ModernParserBridge.flagPlan(engine.splitSourceRule("@js:result"), json: true, dom: false, enabled: true)
        #expect(js.json == nil)
    }

    @Test("SimpleField accepts bare JSON keys only when assumeJSONKeys is true")
    func simpleFieldBareJSONKeysAndCaseInsensitivePrefix() {
        let engine = ModernRuleEngine()
        let row: NSDictionary = ["title": "第1章 测试", "url": "/c/1", "id": 42]
        // Default mode preserves existing simpleFieldGate contract
        #expect(ModernParserBridge.SimpleField.make(engine.splitSourceRule("title")) == nil)
        // JSON row mode unlocks bare keys (七猫 / 纵横 style)
        for key in ["title", "url", "id"] {
            let field = ModernParserBridge.SimpleField.make(
                engine.splitSourceRule(key),
                assumeJSONKeys: true
            )
            #expect(field != nil, "expected bare JSON key \(key)")
            #expect(field?.evaluate(row) == "\(row[key] ?? "")")
        }
        // Case-insensitive @JSon: prefix
        #expect(ModernParserBridge.simpleJSONPathSteps("@JSon:$.title") != nil)
        #expect(ModernParserBridge.simpleJSONPathSteps("@json:$.data.list[0].url") != nil)
    }
}
