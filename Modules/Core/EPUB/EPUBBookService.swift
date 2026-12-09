import UIKit
import YueduCoreText

final class EPUBBookService: @unchecked Sendable {
    static let shared = EPUBBookService()

    private struct SessionCacheKey: Hashable {
        let path: String
        let modified: Date?
        let fileSize: Int?
    }

    private struct CSSInputTaskKey: Hashable {
        let sessionID: ObjectIdentifier
        let spine: Int
    }

    @MainActor
    final class WarmEngineEntry {
        let bookIdentifier: String
        let sessionID: ObjectIdentifier
        let renderSize: CGSize
        let settings: ReaderRenderSettings
        let browserEngine: BrowserLayoutPageEngine
        let coreTextEngine: CoreTextPageEngine
        let scrollEngine: CoreTextScrollEngine
        let chapterDocumentStore: ChapterDocumentStore
        let epubBuilder: EPUBAttributedStringBuilder
        let browserAdditions: BrowserChapterAdditions

        init(
            bookIdentifier: String,
            sessionID: ObjectIdentifier,
            renderSize: CGSize,
            settings: ReaderRenderSettings,
            browserEngine: BrowserLayoutPageEngine,
            coreTextEngine: CoreTextPageEngine,
            scrollEngine: CoreTextScrollEngine,
            chapterDocumentStore: ChapterDocumentStore,
            epubBuilder: EPUBAttributedStringBuilder,
            browserAdditions: BrowserChapterAdditions
        ) {
            self.bookIdentifier = bookIdentifier
            self.sessionID = sessionID
            self.renderSize = renderSize
            self.settings = settings
            self.browserEngine = browserEngine
            self.coreTextEngine = coreTextEngine
            self.scrollEngine = scrollEngine
            self.chapterDocumentStore = chapterDocumentStore
            self.epubBuilder = epubBuilder
            self.browserAdditions = browserAdditions
        }
    }

    @MainActor private var cachedSessions: [SessionCacheKey: PublicationSession] = [:]
    @MainActor private var openingSessions: [SessionCacheKey: Task<PublicationSession, Error>] = [:]
    @MainActor private var cacheOrder: [SessionCacheKey] = []
    @MainActor private var cachedWritingModes: [ObjectIdentifier: BookWritingModes] = [:]
    @MainActor private var cachedTOCChapters: [ObjectIdentifier: [BookChapter]] = [:]
    @MainActor private var cachedStyleResolvers: [ObjectIdentifier: EPUBStyleResolver] = [:]
    @MainActor private var cachedImageCaches: [ObjectIdentifier: NSCache<NSString, UIImage>] = [:]
    @MainActor private var cachedCSSInputs: [ObjectIdentifier: (entries: [Int: CSSFrontendInput], order: [Int])] = [:]
    @MainActor private var inFlightCSSInputTasks: [CSSInputTaskKey: Task<CSSFrontendInput, Never>] = [:]
    @MainActor private var warmEngines: [WarmEngineEntry] = []

    private let maxCachedSessions = 6
    private let maxCachedCSSInputsPerBook = 24
    private let maxWarmEngines = 2
    private var memoryWarningObserver: NSObjectProtocol?

    @MainActor
    func cachedModes(for session: PublicationSession) -> BookWritingModes? {
        cachedWritingModes[ObjectIdentifier(session)]
    }

    @MainActor
    func storeModes(_ modes: BookWritingModes, for session: PublicationSession) {
        cachedWritingModes[ObjectIdentifier(session)] = modes
    }

    @MainActor
    func cachedTOCChapters(for session: PublicationSession) -> [BookChapter]? {
        cachedTOCChapters[ObjectIdentifier(session)]
    }

    @MainActor
    func storeTOCChapters(_ chapters: [BookChapter], for session: PublicationSession) {
        cachedTOCChapters[ObjectIdentifier(session)] = chapters
    }

    @MainActor
    func styleResolver(
        for session: PublicationSession,
        resourceProvider: any BookResourceProvider,
        fontRegistrationService: any FontRegistrationServicing
    ) -> EPUBStyleResolver {
        let id = ObjectIdentifier(session)
        if let existing = cachedStyleResolvers[id] {
            return existing
        }
        let resolver = EPUBStyleResolver(
            resourceProvider: resourceProvider,
            fontRegistrationService: fontRegistrationService
        )
        cachedStyleResolvers[id] = resolver
        return resolver
    }

    @MainActor
    func imageCache(for session: PublicationSession) -> NSCache<NSString, UIImage> {
        let id = ObjectIdentifier(session)
        if let existing = cachedImageCaches[id] {
            return existing
        }
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 24 * 1024 * 1024
        cachedImageCaches[id] = cache
        return cache
    }

    @MainActor
    func cachedCSSInput(for session: PublicationSession, spine: Int) -> CSSFrontendInput? {
        cachedCSSInputs[ObjectIdentifier(session)]?.entries[spine]
    }

    @MainActor
    func storeCSSInput(_ input: CSSFrontendInput, for session: PublicationSession, spine: Int) {
        let id = ObjectIdentifier(session)
        var bucket = cachedCSSInputs[id] ?? (entries: [:], order: [])
        bucket.entries[spine] = input
        bucket.order.removeAll { $0 == spine }
        bucket.order.append(spine)
        while bucket.order.count > maxCachedCSSInputsPerBook {
            let evicted = bucket.order.removeFirst()
            bucket.entries.removeValue(forKey: evicted)
        }
        cachedCSSInputs[id] = bucket
    }

    /// Collect a chapter's CSS once across every adapter sharing this publication.
    /// Shelf prewarm and the reader create separate adapters, so this task registry
    /// deliberately lives at the book-service/session level rather than on an adapter.
    @MainActor
    func cssFrontendInput(
        for session: PublicationSession,
        spine: Int,
        html: String,
        chapterHref: String,
        resourceProvider: any BookResourceProvider,
        styleResolver: EPUBStyleResolver
    ) async -> CSSFrontendInput {
        if let cached = cachedCSSInput(for: session, spine: spine), cached.html == html {
            return cached
        }

        let key = CSSInputTaskKey(sessionID: ObjectIdentifier(session), spine: spine)
        if let existing = inFlightCSSInputTasks[key] {
            AppLogger.parse("reader.chapter.cssInputTask path=sharedJoin spine=\(spine)")
            return await existing.value
        }

        AppLogger.parse("reader.chapter.cssInputTask path=sharedCollect spine=\(spine)")
        let task = Task { @MainActor in
            await EPUBStylesheetIngestion.collect(
                html: html,
                chapterHref: chapterHref,
                resourceProvider: resourceProvider,
                styleResolver: styleResolver
            )
        }
        inFlightCSSInputTasks[key] = task
        let input = await task.value
        storeCSSInput(input, for: session, spine: spine)
        inFlightCSSInputTasks.removeValue(forKey: key)
        return input
    }

    @MainActor
    func warmEngine(
        bookIdentifier: String,
        session: PublicationSession,
        renderSize: CGSize,
        settings: ReaderRenderSettings
    ) -> WarmEngineEntry? {
        let sessionID = ObjectIdentifier(session)
        guard let idx = warmEngines.firstIndex(where: {
            $0.bookIdentifier == bookIdentifier
                && $0.sessionID == sessionID
                && $0.browserEngine.renderSize == renderSize
                && $0.browserEngine.renderSettings == settings
        }) else {
            return nil
        }
        let entry = warmEngines.remove(at: idx)
        warmEngines.append(entry)
        return entry
    }

    @MainActor
    func storeWarmEngine(_ entry: WarmEngineEntry) {
        warmEngines.removeAll {
            $0.bookIdentifier == entry.bookIdentifier && $0.sessionID == entry.sessionID
        }
        warmEngines.append(entry)
        while warmEngines.count > maxWarmEngines {
            warmEngines.removeFirst()
        }
    }

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.warmEngines.removeAll()
                self.cachedCSSInputs.removeAll()
                self.cachedImageCaches.removeAll()
            }
        }
    }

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
        return try await openLocalSession(at: localURL(for: book, using: store))
    }

    @MainActor
    private func openLocalSession(at url: URL) async throws -> PublicationSession {
        let key = cacheKey(for: url)
        if let cached = cachedSessions[key] {
            touchCacheKey(key)
            return cached
        }
        if let opening = openingSessions[key] { return try await opening.value }
        let opening = Task { @MainActor in
            defer { openingSessions.removeValue(forKey: key) }
            let session = try await PublicationSession.open(sourceURL: url)
            storeSession(session, for: key)
            return session
        }
        openingSessions[key] = opening
        return try await opening.value
    }

    @MainActor
    func prewarmLocalSessionIfNeeded(for book: ReadingBook, using store: BookStore) async {
        guard !book.isOnline,
              book.remoteSource == nil,
              book.resolvedPipelineKind == .epub else { return }
        _ = try? await openLocalSession(at: localURL(for: book, using: store))
    }

    @MainActor
    func prewarmTargetChapter(for book: ReadingBook, using store: BookStore) async {
        guard !book.isOnline,
              book.remoteSource == nil,
              book.resolvedPipelineKind == .epub else { return }
        guard let session = try? await openLocalSession(at: localURL(for: book, using: store)),
              !session.chapters.isEmpty else { return }
        let savedSpine = JSONFileReadingPositionStore().loadSync(for: book.id.uuidString)?.spineIndex ?? 0
        let spine = min(max(0, savedSpine), session.chapters.count - 1)
        guard cachedCSSInput(for: session, spine: spine) == nil else {
            AppLogger.parse("reader.chapter.htmlRequest v=1 source=shelf.prewarmTargetChapter spine=\(spine) path=sharedCSSCacheHit")
            return
        }
        let adapter = EPUBBrowserLayoutResourceAdapter(session: session)
        guard let html = try? await adapter.chapterHTML(at: spine, source: "shelf.prewarmTargetChapter") else { return }
        _ = await adapter.cssFrontendInput(forChapter: spine, html: html)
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
                let id = ObjectIdentifier(oldSession)
                cachedWritingModes.removeValue(forKey: id)
                cachedTOCChapters.removeValue(forKey: id)
                cachedImageCaches.removeValue(forKey: id)
                cachedCSSInputs.removeValue(forKey: id)
                if let resolver = cachedStyleResolvers.removeValue(forKey: id) {
                    resolver.cleanupFontFiles()
                }
                warmEngines.removeAll { $0.sessionID == id }
            }
        }
    }
}
