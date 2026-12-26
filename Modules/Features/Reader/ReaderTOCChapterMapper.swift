import Foundation

/// One evictable large TOC, never a reader, store or chapter body. Keep the
/// original array alive: a writer must copy before editing, even for a change
/// to a single middle row. Never save or dereference an escaped pointer.
@MainActor
final class ReaderOpeningTOC {
    static let shared = ReaderOpeningTOC()
    typealias Rows = (chapters: [BookChapter], sourceHrefs: [String?])
    private final class Entry {
        let bookID: UUID
        let refs: [OnlineChapterRef]
        let rows: Rows

        init(bookID: UUID, refs: [OnlineChapterRef]) {
            self.bookID = bookID
            self.refs = refs
            rows = ReaderTOCChapterMapper.lightweightChaptersAndSourceHrefs(from: refs)
        }
    }

    private let cache = NSCache<NSString, Entry>()

    func resolve(bookID: UUID, refs: [OnlineChapterRef]) -> (rows: Rows, hit: Bool) {
        if let previous = cache.object(forKey: "last"), previous.bookID == bookID,
           Self.sameSnapshot(previous.refs, refs) {
            return (previous.rows, true)
        }
        let entry = Entry(bookID: bookID, refs: refs)
        if (1000...20000).contains(refs.count) {
            cache.setObject(entry, forKey: "last")
        }
        return (entry.rows, false)
    }

    static func sameSnapshot(_ a: [OnlineChapterRef], _ b: [OnlineChapterRef]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        return a.withUnsafeBufferPointer { left in
            b.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
        }
    }
}

enum ReaderTOCChapterMapper {
    /// Keep row identity. Array copy-on-write allocates only on the first edit.
    static func correctedRows(_ rows: [BookChapter], refs: [OnlineChapterRef]) -> [BookChapter]? {
        guard rows.count == refs.count else { return nil }
        var result = rows
        var changed = false
        for index in refs.indices {
            let href = refs[index].sanitizedContentURL
            if href != rows[index].href {
                result[index].href = href
                changed = true
            }
        }
        return changed ? result : nil
    }

    /// An online book's table of contents. `index` is the chapter's position in the list —
    /// what the reader fetches, caches and pages by — not `OnlineChapterRef.index`.
    static func chapters(from refs: [OnlineChapterRef]) -> [BookChapter] {
        refs.enumerated().map { offset, ref in
            BookChapter(
                index: offset,
                title: ref.title,
                content: "",
                href: ref.sanitizedContentURL,
                updateTime: ref.updateTime
            )
        }
    }

    /// Fast opening-path mapper: avoids calling `RuleEngine.sanitizeExtractedURL` across 10k+ chapters
    /// before `CoreTextPageEngine` can start. Only `url` and `title` are copied; full sanitization runs
    /// after the opening transition settles.
    static func lightweightChaptersAndSourceHrefs(from refs: [OnlineChapterRef]) -> (chapters: [BookChapter], sourceHrefs: [String?]) {
        var mappedChapters: [BookChapter] = []
        var sourceHrefs: [String?] = []
        mappedChapters.reserveCapacity(refs.count)
        sourceHrefs.reserveCapacity(refs.count)
        for (offset, ref) in refs.enumerated() {
            mappedChapters.append(
                BookChapter(
                    index: offset,
                    title: ref.title,
                    content: "",
                    href: ref.url,
                    updateTime: ref.updateTime
                )
            )
            sourceHrefs.append(ref.url)
        }
        return (mappedChapters, sourceHrefs)
    }

    static func chaptersAndSourceHrefs(from refs: [OnlineChapterRef]) -> (chapters: [BookChapter], sourceHrefs: [String?]) {
        var mappedChapters: [BookChapter] = []
        var sourceHrefs: [String?] = []
        mappedChapters.reserveCapacity(refs.count)
        sourceHrefs.reserveCapacity(refs.count)
        for (offset, ref) in refs.enumerated() {
            let sanitizedURL = ref.sanitizedContentURL
            mappedChapters.append(
                BookChapter(
                    index: offset,
                    title: ref.title,
                    content: "",
                    href: sanitizedURL,
                    updateTime: ref.updateTime
                )
            )
            sourceHrefs.append(sanitizedURL)
        }
        return (mappedChapters, sourceHrefs)
    }

    static func chapters(from tocEntries: [EPUBTocEntry], session: PublicationSession) -> [BookChapter] {
        let spineIndexByHref: [String: Int] = Dictionary(
            session.chapters.map { ($0.href, $0.index) },
            uniquingKeysWith: { first, _ in first }
        )
        let cfiResolver = EPUBCFIResolver(
            spineReferences: session.opfSpineReferences,
            manifestItemsByID: session.opfManifestItemsByID
        )

        var seenTitles: Set<String> = []
        return tocEntries.compactMap { entry -> BookChapter? in
            let (hrefWithoutFragment, entryFragment) = splitHref(entry.href)
            let cfi = entryFragment.flatMap(EPUBCFIResolver.parse) ?? EPUBCFIResolver.parse(entry.href)
            let resolvedIndex = cfi.flatMap {
                cfiResolver.resolveSpineIndex($0, chapters: session.chapters)
            } ?? resolveHrefIndex(hrefWithoutFragment, in: spineIndexByHref)
            ?? 0

            let normalizedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if normalizedTitle.isEmpty { return nil }

            let fragment = cfi == nil
                ? entryFragment
                : cfiFragment(from: entry.href, entryFragment: entryFragment)
            let dedupeKey = "\(resolvedIndex):\(fragment ?? ""):\(normalizedTitle)"
            if seenTitles.contains(dedupeKey) { return nil }
            seenTitles.insert(dedupeKey)

            let resolvedHref = cfi == nil
                ? hrefWithoutFragment
                : session.chapters.first(where: { $0.index == resolvedIndex })?.href ?? hrefWithoutFragment

            return BookChapter(
                index: resolvedIndex,
                title: entry.title,
                content: "",
                href: resolvedHref,
                level: entry.level,
                fragment: fragment
            )
        }
    }

    private static func splitHref(_ href: String) -> (hrefWithoutFragment: String, fragment: String?) {
        guard let hashIndex = href.firstIndex(of: "#") else {
            return (href, nil)
        }
        let hrefWithoutFragment = String(href[..<hashIndex])
        let fragment = String(href[href.index(after: hashIndex)...])
        return (hrefWithoutFragment, fragment.isEmpty ? nil : fragment)
    }

    private static func resolveHrefIndex(_ href: String, in spineIndexByHref: [String: Int]) -> Int? {
        spineIndexByHref[href]
            ?? spineIndexByHref.first(where: {
                href.hasSuffix($0.key) || $0.key.hasSuffix(href)
            })?.value
    }

    private static func cfiFragment(from href: String, entryFragment: String?) -> String? {
        if let entryFragment, EPUBCFIResolver.parse(entryFragment) != nil {
            return entryFragment
        }
        guard let range = href.range(of: "epubcfi(") else {
            return entryFragment
        }
        return String(href[range.lowerBound...])
    }
}
