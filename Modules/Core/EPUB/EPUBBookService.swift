import UIKit

final class EPUBBookService: @unchecked Sendable {
    static let shared = EPUBBookService()

    private struct SessionCacheKey: Hashable {
        let path: String
        let modified: Date?
        let fileSize: Int?
    }

    @MainActor private var cachedSessions: [SessionCacheKey: PublicationSession] = [:]
    @MainActor private var cacheOrder: [SessionCacheKey] = []
    @MainActor private var cachedWritingModes: [ObjectIdentifier: BookWritingModes] = [:]
    private let maxCachedSessions = 6

    @MainActor
    func cachedModes(for session: PublicationSession) -> BookWritingModes? {
        cachedWritingModes[ObjectIdentifier(session)]
    }

    @MainActor
    func storeModes(_ modes: BookWritingModes, for session: PublicationSession) {
        cachedWritingModes[ObjectIdentifier(session)] = modes
    }

    private init() {}

    func localURL(for book: ReadingBook, using store: BookStore) -> URL {
        store.localEPUBURL(for: book)
    }

    @MainActor
    func openSession(for book: ReadingBook, using store: BookStore, remoteLibrary: (any RemoteLibraryServing)? = nil) async throws -> PublicationSession {
        if book.remoteSource != nil {
            let remoteLibrary = remoteLibrary ?? RemoteLibraryService.shared
            _ = try await remoteLibrary.prepare(bookID: book.id, store: store)
            guard let session = remoteLibrary.publication(bookID: book.id) else {
                throw RemoteLibraryError.missingBook
            }
            return session
        }
        let url = localURL(for: book, using: store)
        let key = cacheKey(for: url)
        if let cached = cachedSessions[key] {
            touchCacheKey(key)
            return cached
        }
        let session = try await PublicationSession.open(sourceURL: url)
        storeSession(session, for: key)
        return session
    }

    @MainActor
    func prewarmLocalSessionIfNeeded(for book: ReadingBook, using store: BookStore) async {
        guard !book.isOnline,
              book.remoteSource == nil,
              book.resolvedPipelineKind == .epub else { return }
        let url = localURL(for: book, using: store)
        let key = cacheKey(for: url)
        guard cachedSessions[key] == nil else { return }
        if let session = try? await PublicationSession.open(sourceURL: url) {
            storeSession(session, for: key)
        }
    }

    func extractCoverImage(from sourceURL: URL) async -> UIImage? {
        await PublicationSession.extractCoverImage(sourceURL: sourceURL)
    }

    private func cacheKey(for url: URL) -> SessionCacheKey {
        let standardized = url.standardizedFileURL
        let values = try? standardized.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return SessionCacheKey(
            path: standardized.path,
            modified: values?.contentModificationDate,
            fileSize: values?.fileSize
        )
    }

    @MainActor
    private func touchCacheKey(_ key: SessionCacheKey) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    @MainActor
    private func storeSession(_ session: PublicationSession, for key: SessionCacheKey) {
        cachedSessions[key] = session
        touchCacheKey(key)
        while cacheOrder.count > maxCachedSessions {
            let evicted = cacheOrder.removeFirst()
            if let oldSession = cachedSessions.removeValue(forKey: evicted) {
                cachedWritingModes.removeValue(forKey: ObjectIdentifier(oldSession))
            }
        }
    }
}
