import Foundation
import os

/// Which hosts a source's requests actually go to, so a connection can be warmed before the
/// first one. A source whose URL rules are `@js:` (or `data:`) hides its real host inside the
/// script, so neither the chapter URL nor `bookSourceUrl` names it. Two layers cover that:
/// - learned: every host a `java.*` request really reached, kept per source (most recent first);
/// - seeded: `http(s)://` literals in the source's own rule scripts, for a source's first use.
enum SourceWarmHosts {

    static let maxHosts = 8
    static let storeKey = "net.hosts"

    private static let learnedCache = OSAllocatedUnfairLock(initialState: [String: [String]]())
    /// The literal scan reads the whole rule text of a source; once per edit is enough.
    private static let seedCache = OSAllocatedUnfairLock(initialState: [String: [String]]())

    /// `scheme://host[:port]` of a URL string, lowercased; nil for anything that is not http(s).
    static func origin(of urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = trimmed.components(separatedBy: ",{").first ?? trimmed
        // Only the origin matters, and an unencoded query or fragment must not fail the parse.
        let bare = head.prefix { $0 != "?" && $0 != "#" }
        guard let components = URLComponents(string: String(bare)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = components.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }
        return "\(scheme)://\(host)\(components.port.map { ":\($0)" } ?? "")"
    }

    /// Hosts written as literals in the source's rule scripts, most mentioned first.
    static func literalHosts(in source: BookSource) -> [String] {
        let key = "\(source.bookSourceUrl)#\(source.lastUpdateTime)"
        if let cached = seedCache.withLock({ $0[key] }) { return cached }
        let hosts = scanLiteralHosts(in: source)
        seedCache.withLock { $0[key] = hosts }
        return hosts
    }

    private static func scanLiteralHosts(in source: BookSource) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var text = source.header + "\n" + source.jsLib + "\n"
        func append<T: Encodable>(_ value: T) {
            if let data = try? encoder.encode(value), let s = String(data: data, encoding: .utf8) {
                text += s + "\n"
            }
        }
        append(source.ruleBookInfo)
        append(source.ruleToc)
        append(source.ruleContent)
        guard let regex = try? NSRegularExpression(pattern: "https?://[A-Za-z0-9.-]+(:[0-9]+)?") else { return [] }
        let ns = text as NSString
        var counts: [String: Int] = [:]
        var order: [String] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let host = origin(of: ns.substring(with: match.range)) else { continue }
            if counts[host] == nil { order.append(host) }
            counts[host, default: 0] += 1
        }
        let ranked = order.enumerated().sorted {
            let a = counts[$0.element] ?? 0, b = counts[$1.element] ?? 0
            return a != b ? a > b : $0.offset < $1.offset
        }.map(\.element)
        return Array(ranked.prefix(maxHosts))
    }

    /// Hosts earlier requests of this source reached, most recent first.
    static func learnedHosts(for sourceUrl: String) -> [String] {
        guard !sourceUrl.isEmpty else { return [] }
        if let cached = learnedCache.withLock({ $0[sourceUrl] }) { return cached }
        let stored = BookSourceRuntimeStateStore.shared.sourceValue(for: sourceUrl, key: storeKey)?
            .split(separator: "\n").map(String.init) ?? []
        learnedCache.withLock { $0[sourceUrl] = stored }
        return stored
    }

    /// Remembers that a request of `sourceUrl` reached `urlString`'s host.
    static func record(urlString: String, sourceUrl: String) {
        guard !sourceUrl.isEmpty, let origin = origin(of: urlString) else { return }
        var list = learnedHosts(for: sourceUrl)
        if list.first == origin { return }
        list.removeAll { $0 == origin }
        list.insert(origin, at: 0)
        if list.count > maxHosts { list.removeLast(list.count - maxHosts) }
        // `withLock`'s body runs concurrently: it gets the finished value, not the `var`.
        let updated = list
        learnedCache.withLock { $0[sourceUrl] = updated }
        BookSourceRuntimeStateStore.shared.setSourceValue(
            updated.joined(separator: "\n"), for: sourceUrl, key: storeKey
        )
    }

    /// What to warm for `source`: learned, then literals, then its own URL; no duplicates.
    static func hosts(for source: BookSource) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let own = origin(of: source.bookSourceUrl).map { [$0] } ?? []
        for host in learnedHosts(for: source.bookSourceUrl) + literalHosts(in: source) + own
        where seen.insert(host).inserted {
            result.append(host)
        }
        return Array(result.prefix(maxHosts))
    }

    /// Test hook: forgets the in-memory copy so the next read goes to the store.
    static func resetMemoryForTesting() {
        learnedCache.withLock { $0.removeAll() }
    }
}
