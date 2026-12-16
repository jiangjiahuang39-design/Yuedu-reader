import Foundation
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
        source.ruleToc.chapterList = "<js>JSON.parse(result).data</js>"
        source.ruleToc.chapterName = "$.title"
        source.ruleToc.chapterUrl = """
        <js>
        let content = java.base64Encode(JSON.stringify({ item_id: result.item_id, token: result.token }));
        `data:;base64,${content},{"type":"qm"}`;
        </js>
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
}
