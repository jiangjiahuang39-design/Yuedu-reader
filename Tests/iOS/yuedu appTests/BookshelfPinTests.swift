import Foundation
import Testing
@testable import yuedu_app

/// 置頂 on the shelf (feedback #17): a pinned book comes first in every order, and a book
/// nobody pinned encodes exactly as before, so its sync hash does not change.
@MainActor
struct BookshelfPinTests {
    @Test func supplementalEPUBRespectsLocalSlotsAndRecency() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let slots = [book("one"), book("two")]
        var epub = ReadingBook(title: "recent", contentFilename: "recent.epub")
        epub.source = "local_epub"
        var older = ReadingBook(title: "older", contentFilename: "older.epub")
        older.source = "local_epub"
        #expect(supplementalShelfEPUB([epub], candidates: slots, now: now) == nil)
        older.lastOpenedDate = now.addingTimeInterval(-31 * 86400)
        #expect(supplementalShelfEPUB([older], candidates: slots, now: now) == nil)
        older.lastOpenedDate = now.addingTimeInterval(-86400)
        epub.lastOpenedDate = now
        let books = slots + [older, epub]
        #expect(supplementalShelfEPUB(books, candidates: slots, now: now)?.id == epub.id)
        #expect(supplementalShelfEPUB(books, candidates: [slots[0], epub], now: now) == nil)
    }

    @Test func prewarmMatchesStableSort() {
        let books = (0..<40).map { index -> ReadingBook in
            var item = book(String(index))
            item.lastOpenedDate = index % 3 == 0 ? nil : Date(timeIntervalSince1970: Double(index % 5))
            return item
        }
        for count in [0, 1, 3, 40] {
            let input = Array(books.prefix(count))
            for limit in [2, 4] {
                let expected = input.filter { $0.title != "4" }.sorted {
                    ($0.lastOpenedDate ?? .distantPast) > ($1.lastOpenedDate ?? .distantPast)
                }
                let actual = recentShelfBooks(input, limit: limit) { $0.title != "4" }
                #expect(actual.map(\.id) == expected.prefix(limit).map(\.id))
            }
        }
    }

    private func book(_ title: String, pinnedAt: Date? = nil) -> ReadingBook {
        var book = ReadingBook(title: title, contentFilename: "\(title).txt")
        book.pinnedAt = pinnedAt
        return book
    }

    @Test("pinned books come first in every order, the latest pinned on top")
    func pinnedFirstInEveryOrder() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let books = [
            book("A"), book("B", pinnedAt: early), book("C"), book("D", pinnedAt: late),
        ]
        for order in [BookSortOrder.manual, .recentlyRead, .title, .author] {
            let titles = order.sorted(books).map(\.title)
            #expect(Array(titles.prefix(2)) == ["D", "B"], "\(order)")
        }
        // 手動 keeps the unpinned books where the shelf holds them.
        #expect(BookSortOrder.manual.sorted(books).map(\.title) == ["D", "B", "A", "C"])
    }

    @Test("no pinned book leaves the order untouched")
    func noPinnedBooks() {
        let books = [book("B"), book("A")]
        #expect(BookSortOrder.pinnedFirst(books).map(\.title) == ["B", "A"])
    }

    @Test("an unpinned book does not write the new key")
    func unpinnedBookEncodesAsBefore() throws {
        let json = String(decoding: try JSONEncoder().encode(book("Plain")), as: UTF8.self)
        #expect(!json.contains("pinnedAt"))
    }

    @Test("a pin survives encoding")
    func pinRoundTrips() throws {
        let pinned = book("Pinned", pinnedAt: Date(timeIntervalSince1970: 3_000))
        let decoded = try JSONDecoder().decode(ReadingBook.self, from: JSONEncoder().encode(pinned))
        #expect(decoded.isPinned)
        #expect(decoded.pinnedAt == pinned.pinnedAt)
    }

    @Test("setPinned pins and unpins through the store")
    func storePinsAndUnpins() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookshelfPin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books_meta.json"))
        let target = book("Target")
        store.replaceBooksFromSync([book("Other"), target])

        store.setPinned(true, bookId: target.id)
        #expect(store.books.first { $0.id == target.id }?.isPinned == true)

        store.setPinned(false, bookId: target.id)
        #expect(store.books.first { $0.id == target.id }?.pinnedAt == nil)
        store.waitForQueuedWrites()
    }
}
