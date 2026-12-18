import Foundation
import Testingimport Foundation
import Testing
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
        #expect(!simple("{{java.getString('$.isFree') == 'true' ? 'y' : 'n'}}"))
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
}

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
        #expect(!simple("$.title@js:'x'"))
        #expect(!simple("{{java.getString('$.isFree') == 'true' ? 'y' : 'n'}}"))
        #expect(!simple("$.title##\\s+##"))
        #expect(!simple("a@href"))
        #expect(!simple("{{$.serialName##正文卷.##}}"))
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
        #expect(needs("{{java.getString('$.isFree') == 'true' ? 'y' : 'n'}}"))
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
        let rowDependent = [
            "{{result.id}}",
            "{{java.getString('$.isFree') == 'true' ? 'Y' : 'N'}}",
            "{{$.serialName}}",
        ]
        for rule in rowDependent {
            let rules = engine.splitSourceRule(rule)
            let field = ModernParserBridge.SimpleField.make(rules) { _ in "X" }
            if rule.contains("$.serialName") {
                // pure JSONPath — becomes a path piece, not a JS call
                #expect(field != nil, "\(rule)")
            } else {
                #expect(field == nil, "expected no simple field for row-dependent \(rule)")
            }
        }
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
}
