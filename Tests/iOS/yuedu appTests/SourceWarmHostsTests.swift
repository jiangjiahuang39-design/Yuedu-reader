import Foundation
import Testing
@testable import yuedu_app

@Suite("Source warm-up hosts")
struct SourceWarmHostsTests {

    private func makeSource(url: String, toc: String = "", content: String = "") throws -> BookSource {
        let object: [String: Any] = [
            "bookSourceName": "t",
            "bookSourceUrl": url,
            "ruleToc": ["chapterUrl": toc],
            "ruleContent": ["content": content],
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(BookSource.self, from: data)
    }

    private func uniqueURL() -> String { "https://warm-\(UUID().uuidString.lowercased()).example#test" }

    @Test("origin keeps scheme, host and port, and rejects non-http")
    func origin() {
        #expect(SourceWarmHosts.origin(of: "HTTPS://Api.Example.com/x?y=1") == "https://api.example.com")
        #expect(SourceWarmHosts.origin(of: "http://a.com:8080/p,{\"method\":\"POST\"}") == "http://a.com:8080")
        #expect(SourceWarmHosts.origin(of: "data:;base64,AAAA,{}") == nil)
        #expect(SourceWarmHosts.origin(of: "not a url") == nil)
    }

    @Test("literal hosts come from rule scripts, most mentioned first")
    func literals() throws {
        let source = try makeSource(
            url: "https://main.example#x",
            toc: "@js:'https://api-a.example/list?'+x",
            content: "@js:ajax('https://api-b.example/c'); ajax('https://api-b.example/d');"
        )
        let hosts = SourceWarmHosts.literalHosts(in: source)
        #expect(hosts.first == "https://api-b.example")
        #expect(hosts.contains("https://api-a.example"))
    }

    @Test("recording learns the newest first, dedups, caps, and persists")
    func learning() {
        let key = uniqueURL()
        SourceWarmHosts.record(urlString: "https://one.example/a", sourceUrl: key)
        SourceWarmHosts.record(urlString: "https://two.example/a", sourceUrl: key)
        SourceWarmHosts.record(urlString: "https://one.example/b", sourceUrl: key)
        #expect(SourceWarmHosts.learnedHosts(for: key) == ["https://one.example", "https://two.example"])
        for i in 0..<12 { SourceWarmHosts.record(urlString: "https://h\(i).example/", sourceUrl: key) }
        #expect(SourceWarmHosts.learnedHosts(for: key).count == SourceWarmHosts.maxHosts)
        let before = SourceWarmHosts.learnedHosts(for: key)
        SourceWarmHosts.resetMemoryForTesting()
        #expect(SourceWarmHosts.learnedHosts(for: key) == before)
    }

    @Test("hosts(for:) merges learned, literal and own host without duplicates")
    func merged() throws {
        let key = uniqueURL()
        let source = try makeSource(url: key, content: "@js:ajax('https://api-b.example/c')")
        SourceWarmHosts.record(urlString: "https://api-b.example/z", sourceUrl: key)
        let hosts = SourceWarmHosts.hosts(for: source)
        #expect(hosts.first == "https://api-b.example")
        #expect(Set(hosts).count == hosts.count)
        #expect(hosts.contains(SourceWarmHosts.origin(of: key)!))
    }
}
