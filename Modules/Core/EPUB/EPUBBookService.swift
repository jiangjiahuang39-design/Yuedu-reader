import UIKit
import YueduCoreText

final class EPUBBookService: @unchecked Sendable {
    static let shared = EPUBBookService()

    private struct SessionCacheKey: Hashable {
        let path: String
        let modified: Date?
        let fileSize: Int?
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

    /// Shares one CSS ingestion operation between shelf prewarming and browser admission.
    /// The HTML/token pair prevents an older request from clearing a newer in-flight entry.
    @MainActor
    private struct CSSInputTaskEntry {
        let html: String
        let token: UUID
        let task: Task<CSSFrontendInput, Never>
    }

    @MainActor
    private var inFlightCSSInputs: [ObjectIdentifier: [Int: CSSInputTaskEntry]] = [:]

    @MainActor
    func cssFrontendInput(
        for session: PublicationSession,
        spine: Int,
        html: String,
        chapterHref: String,
        resourceProvider: any BookResourceProvider,
        styleResolver: EPUBStyleResolver
    ) async -> CSSFrontendInput {
        let sessionID = ObjectIdentifier(session)

        if let cached = cachedCSSInput(for: session, spine: spine), cached.html == html {
            AppLogger.parse("reader.css.sharedCacheHit spine=\(spine)")
            return cached
        }

        if let existing = inFlightCSSInputs[sessionID]?[spine], existing.html == html {
            AppLogger.parse("reader.css.sharedJoin spine=\(spine)")
            let input = await existing.task.value
            storeCSSInput(input, for: session, spine: spine)
            if inFlightCSSInputs[sessionID]?[spine]?.token == existing.token {
                inFlightCSSInputs[sessionID]?.removeValue(forKey: spine)
            }
            return input
        }

        let token = UUID()
        AppLogger.parse("reader.css.sharedCollect spine=\(spine)")
        let task = Task { @MainActor in
            await EPUBStylesheetIngestion.collect(
                html: html,
                chapterHref: chapterHref,
                resourceProvider: resourceProvider,
                styleResolver: styleResolver
            )
        }
        inFlightCSSInputs[sessionID, default: [:]][spine] = CSSInputTaskEntry(
            html: html,
            token: token,
            task: task
        )

        let input = await task.value
        storeCSSInput(input, for: session, spine: spine)
        if inFlightCSSInputs[sessionID]?[spine]?.token == token {
            inFlightCSSInputs[sessionID]?.removeValue(forKey: spine)
            if inFlightCSSInputs[sessionID]?.isEmpty == true {
                inFlightCSSInputs.removeValue(forKey: sessionID)
            }
        }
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
            // DIAGNOSTIC (P0): report which field differs for each stored engine.
            let desc = warmEngines.map {
                "[book=\($0.bookIdentifier == bookIdentifier) session=\($0.sessionID == sessionID) size=\($0.browserEngine.renderSize == renderSize)(\($0.browserEngine.renderSize)) settings=\($0.browserEngine.renderSettings == settings)]"
            }.joined(separator: " ")
            AppLogger.info("⟐ warmEngine.missDetail want=\(renderSize) stored=\(warmEngines.count) \(desc)")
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
        let startedAt = CACurrentMediaTime()
        let key = cacheKey(for: url)
        if let cached = cachedSessions[key] {
            touchCacheKey(key)
            AppLogger.info("⟐ reader.session.open path=cacheHit elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) file=\(url.lastPathComponent)")
            return cached
        }
        if let opening = openingSessions[key] {
            AppLogger.info("⟐ reader.session.open path=inFlightJoin file=\(url.lastPathComponent)")
            let session = try await opening.value
            AppLogger.info("⟐ reader.session.open path=inFlightJoinDone elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) file=\(url.lastPathComponent)")
            return session
        }
        AppLogger.info("⟐ reader.session.open path=newOpen file=\(url.lastPathComponent)")
        // DIAGNOSTIC (P0): why did the cache miss? Dump this key vs. what is cached.
        let cachedDesc = cachedSessions.keys.map { "[\(URL(fileURLWithPath: $0.path).lastPathComponent) mtime=\($0.modified?.timeIntervalSince1970 ?? -1) size=\($0.fileSize ?? -1)]" }.joined(separator: " ")
        let samePath = cachedSessions.keys.contains { $0.path == key.path }
        AppLogger.info("⟐ reader.session.cacheMiss key=[mtime=\(key.modified?.timeIntervalSince1970 ?? -1) size=\(key.fileSize ?? -1)] pathMatchesCached=\(samePath) cachedCount=\(cachedSessions.count) cached=\(cachedDesc) order=\(cacheOrder.count)")
        // `.userInitiated` regardless of the caller: the shelf prewarm runs at
        // `.utility`, but a tap waits on this very task (inFlightJoin), so a
        // low-priority parse would be what the user is blocked behind.
        let opening = Task(priority: .userInitiated) { @MainActor in
            defer { openingSessions.removeValue(forKey: key) }
            let session = try await PublicationSession.open(sourceURL: url)
            storeSession(session, for: key)
            return session
        }
        openingSessions[key] = opening
        let session = try await opening.value
        AppLogger.info("⟐ reader.session.open path=newOpenDone elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) chapters=\(session.chapters.count) file=\(url.lastPathComponent)")
        return session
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
        let startedAt = CACurrentMediaTime()
        let url = localURL(for: book, using: store)
        AppLogger.info("⟐ reader.prewarm.begin bookID=\(book.id) file=\(url.lastPathComponent)")
        guard let session = try? await openLocalSession(at: url),
              !session.chapters.isEmpty else {
            AppLogger.info("⟐ reader.prewarm.end path=sessionUnavailable elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) bookID=\(book.id)")
            return
        }
        let bookIDString = book.id.uuidString
        let savedSpine = await Task.detached(priority: .userInitiated) {
            JSONFileReadingPositionStore().loadSync(for: bookIDString)?.spineIndex ?? 0
        }.value
        let spine = min(max(0, savedSpine), session.chapters.count - 1)
        let cachedInput = cachedCSSInput(for: session, spine: spine)
        let adapter = EPUBBrowserLayoutResourceAdapter(session: session)
        let html: String
        let shouldCollectCSS: Bool
        if let cachedInput {
            shouldCollectCSS = false
            AppLogger.parse("reader.chapter.htmlRequest v=1 source=shelf.prewarmTargetChapter spine=\(spine) path=sharedCSSCacheHit")
            html = cachedInput.html
        } else {
            shouldCollectCSS = true
            let htmlStartedAt = CACurrentMediaTime()
            guard let loadedHTML = try? await adapter.chapterHTML(at: spine, source: "shelf.prewarmTargetChapter") else {
                AppLogger.info("⟐ reader.prewarm.end path=htmlFailed spine=\(spine) elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) bookID=\(book.id)")
                return
            }
            html = loadedHTML
            AppLogger.info("⟐ reader.prewarm.htmlDone spine=\(spine) elapsedMs=\(Int((CACurrentMediaTime() - htmlStartedAt) * 1000)) htmlBytes=\(html.utf8.count) bookID=\(book.id)")
        }

        let renderWidth = UIScreen.main.bounds.width
        let imagePrewarmTask = Task(priority: .userInitiated) {
            let imageStartedAt = CACurrentMediaTime()
            AppLogger.parse("reader.prewarm.imageBegin spine=\(spine)")
            let images = await adapter.prefetchImages(
                forChapter: spine, html: html, renderWidth: renderWidth
            )
            AppLogger.parse("reader.prewarm.imageDone spine=\(spine) count=\(images.count) elapsedMs=\(Int((CACurrentMediaTime() - imageStartedAt) * 1000))")
            return images.count
        }

        if shouldCollectCSS {
            let cssStartedAt = CACurrentMediaTime()
            _ = await adapter.cssFrontendInput(forChapter: spine, html: html)
            AppLogger.info("⟐ reader.prewarm.cssDone spine=\(spine) elapsedMs=\(Int((CACurrentMediaTime() - cssStartedAt) * 1000)) totalElapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) bookID=\(book.id)")
        }
        _ = await imagePrewarmTask.value
        AppLogger.info("⟐ reader.prewarm.end path=completed spine=\(spine) elapsedMs=\(Int((CACurrentMediaTime() - startedAt) * 1000)) bookID=\(book.id)")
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
        AppLogger.info("⟐ reader.session.stored mtime=\(key.modified?.timeIntervalSince1970 ?? -1) size=\(key.fileSize ?? -1) count=\(cachedSessions.count)")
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