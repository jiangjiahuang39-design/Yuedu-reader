import YueduCoreText
import Foundation
import SwiftSoup
import UIKit

/// EPUB implementation of `BrowserLayoutResourceProviding`. Wraps the same
/// `PublicationSession` + `EPUBStyleResolver` machinery the legacy engine uses
/// (one data path for CSS/fonts/images — no parallel loaders).
@MainActor
final class EPUBBrowserLayoutResourceAdapter: BrowserLayoutResourceProviding {
    var declaredLanguage: String? { session.language }

    private let session: PublicationSession
    private let resourceAdapter: ReadiumBookResourceAdapter
    private let styleResolver: EPUBStyleResolver
    private let imageCache: NSCache<NSString, UIImage>
    private var cssInputCache: [Int: CSSFrontendInput] = [:]
    private var inFlightHTMLTasks: [Int: Task<String, Error>] = [:]
    private var cachedBookFontResolver: (faceCount: Int, variantCount: Int, resolver: BrowserDocumentFontResolver)?

    init(
        session: PublicationSession,
        fontRegistrationService: any FontRegistrationServicing = CoreTextFontRegistrationService()
    ) {
        self.session = session
        let adapter = ReadiumBookResourceAdapter(session: session)
        self.resourceAdapter = adapter
        self.styleResolver = EPUBBookService.shared.styleResolver(
            for: session,
            resourceProvider: adapter,
            fontRegistrationService: fontRegistrationService
        )
        self.imageCache = EPUBBookService.shared.imageCache(for: session)
    }

    var chapterCount: Int { session.chapters.count }

    /// Debug aid: how many CSS entries the manifest reading order declares.
    func manifestCSSCount() -> Int {
        resourceAdapter.cssResourceHrefs().count
    }

    func chapterTitle(at index: Int) -> String {
        guard session.chapters.indices.contains(index) else { return "" }
        return session.chapters[index].title
    }

    func chapterSourceHref(at index: Int) -> String? {
        guard session.chapters.indices.contains(index) else { return nil }
        return session.chapters[index].href
    }

    func chapterHTML(at index: Int) async throws -> String {
        try await chapterHTML(at: index, source: "browser.unspecified")
    }

    func chapterHTML(at index: Int, source: String) async throws -> String {
        // Direction probing and layout consume the same publication chapter.
        // Ingestion already retained its source; do not read it from the ZIP again.
        if let input = ingestedCSSFrontendInput(forChapter: index) {
            AppLogger.parse("reader.chapter.htmlRequest v=1 source=\(source) spine=\(index) path=ingestedCSSCache")
            return input.html
        }
        if let existing = inFlightHTMLTasks[index] {
            AppLogger.parse("reader.chapter.htmlRequest v=1 source=\(source) spine=\(index) path=inFlightJoin")
            return try await existing.value
        }
        let start = SourcePerfTrace.now
        let session = self.session
        AppLogger.parse("reader.chapter.htmlRequest v=1 source=\(source) spine=\(index) path=publicationRead")
        let task = Task.detached(priority: .userInitiated) {
            try await session.chapterHTML(at: index)
        }
        inFlightHTMLTasks[index] = task
        defer {
            inFlightHTMLTasks.removeValue(forKey: index)
            SourcePerfTrace.record("reader.chapter.html", "source=\(source) spine=\(index)", since: start, thresholdMs: 20)
        }
        return try await task.value
    }

    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment {
        guard let chapterHref = chapterSourceHref(at: index) else { return media }
        func resolve(_ source: String) -> String {
            if let url = URL(string: source), url.scheme != nil { return source }
            let href = EPUBStyleResolver.resolveImageHref(source, chapterHref: chapterHref)
            return resourceAdapter.resourceURL(for: href).absoluteString
        }
        return EPUBMediaAttachment(
            kind: media.kind, sourceHref: resolve(media.sourceHref), mediaType: media.mediaType,
            title: media.title, posterHref: media.posterHref.map(resolve)
        )
    }

    // MARK: - CSS

    func processedCSS(forChapter index: Int) async -> [String] {
        // Compatibility projection for pre-migration corpus diagnostics.
        // Those direct layout callers historically expect fonts to be ready.
        // Production admission uses cssFrontendInput, which never fetches fonts.
        if let cached = cssInputCache[index] {
            await styleResolver.registerAllPendingFontFaces()
            return cached.productionStylesheetTexts
        }
        do {
            let html = try await chapterHTML(at: index)
            let input = await cssFrontendInput(forChapter: index, html: html)
            await styleResolver.registerAllPendingFontFaces()
            return input.productionStylesheetTexts
        } catch {
            AppLogger.parse("[EPUBStylesheetIngestion] chapter load failed: \(error)")
            return []
        }
    }

    /// The chapter's input as ingestion last produced it, without reading the chapter again: `nil` until
    /// something has ingested it.
    func ingestedCSSFrontendInput(forChapter index: Int) -> CSSFrontendInput? {
        cssInputCache[index] ?? EPUBBookService.shared.cachedCSSInput(for: session, spine: index)
    }

    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        await cssFrontendInput(forChapter: index, html: html, source: "browser.layout")
    }

    func cssFrontendInput(forChapter index: Int, html: String, source: String = "browser.layout") async -> CSSFrontendInput {
        if let cached = cssInputCache[index], cached.html == html {
            AppLogger.parse("reader.css.localCacheHit source=\(source) spine=\(index)")
            return cached
        }
        if let shared = EPUBBookService.shared.cachedCSSInput(for: session, spine: index), shared.html == html {
            AppLogger.parse("reader.css.sharedCacheHit source=\(source) spine=\(index)")
            cssInputCache[index] = shared
            return shared
        }
        guard session.chapters.indices.contains(index) else {
            return CSSFrontendInput(html: html, stylesheets: [])
        }

        let input = await EPUBBookService.shared.cssFrontendInput(
            for: session,
            spine: index,
            html: html,
            chapterHref: session.chapters[index].href,
            resourceProvider: resourceAdapter,
            styleResolver: styleResolver
        )
        cssInputCache[index] = input
        return input
    }

    // MARK: - Images

    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: UIImage] {
        guard session.chapters.indices.contains(index) else { return [:] }
        let extractionStart = SourcePerfTrace.now
        let sources: Set<String>
        do {
            if !html.contains("<img") && !html.contains("<image")
                && !html.contains("<IMG") && !html.contains("<IMAGE") {
                sources = []
            } else {
                sources = try await Task.detached(priority: .userInitiated) {
                    try HTMLResourceReferences.imageSources(in: html)
                }.value
            }
            SourcePerfTrace.record(
                "browser.image.extract",
                "spine=\(index) count=\(sources.count) htmlBytes=\(html.utf8.count)",
                since: extractionStart,
                thresholdMs: 0
            )
        } catch {
            // The chapter's own layout parses the same HTML and reports its failure; this
            // only means no picture is fetched ahead of it.
            SourcePerfTrace.record(
                "browser.image.extract",
                "spine=\(index) failed=\(error)",
                since: extractionStart,
                thresholdMs: 0
            )
            AppLogger.parse("Browser image prefetch could not read the chapter's pictures",
                            context: ["spine": "\(index)", "error": "\(error)"])
            return [:]
        }
        var images: [String: UIImage?] = [:]
        // NOTE: the root background-image is deliberately NOT collected here.
        // It is paint-only (never affects layout), and scanning the stylesheets
        // for it meant a SECOND parser deciding what the source string is —
        // which is exactly how the fetched key and the painted key drifted
        // apart. The engine now asks the COMPUTED style tree for that source
        // and fetches it through `loadImage`, so the two cannot disagree.
        for src in sources {
            let itemStart = SourcePerfTrace.now
            let image = await loadImage(forChapter: index, source: src, renderWidth: renderWidth)
            SourcePerfTrace.record(
                "browser.image.item",
                "spine=\(index) result=\(image == nil ? "miss" : "ok") source=\(src.hasPrefix("data:") ? "data" : (URL(string: src)?.scheme ?? "relative"))",
                since: itemStart,
                thresholdMs: 0
            )
            images[src] = image
        }
        return images.compactMapValues { $0 }
    }

    func loadImage(forChapter index: Int, source src: String, renderWidth: CGFloat) async -> UIImage? {
        guard session.chapters.indices.contains(index) else { return nil }
        let chapterHref = session.chapters[index].href
        // `data:` and `http(s)` are NOT publication resources, and a browser
        // renders both: the first carries its bytes in the document, the second
        // is fetched. `OnlineImageLoader` already owns exactly that — bounded by
        // a hard timeout, and it rasterizes SVG data URIs through the shared
        // WebView rasterizer. Reused rather than re-implemented so the reader
        // keeps ONE remote/inline image path.
        if OnlineImageLoader.canLoad(src) {
            let onlineStart = SourcePerfTrace.now
            let image = await OnlineImageLoader.load(src: src, renderWidth: renderWidth)
            SourcePerfTrace.record(
                "browser.image.online",
                "spine=\(index) result=\(image == nil ? "miss" : "ok")",
                since: onlineStart,
                thresholdMs: 0
            )
            if image == nil {
                AppLogger.render("[BrowserLayout] loadImage: online loader returned nil spine=\(index) prefix=\(src.prefix(60))")
            }
            return image
        }
        SourcePerfTrace.event("browser.image.requestURL.begin", "spine=\(index)")
        guard let url = requestURL(forSource: src, chapterHref: chapterHref) else {
            SourcePerfTrace.event("browser.image.requestURL.failed", "spine=\(index)")
            AppLogger.render("[BrowserLayout] loadImage: unresolvable source spine=\(index) prefix=\(src.prefix(60))")
            return nil
        }
        SourcePerfTrace.event("browser.image.requestURL.end", "spine=\(index) href=\(url.lastPathComponent)")
        let cacheKey = url.absoluteString as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            AppLogger.parse("browser.image.cacheHit spine=\(index) url=\(url.lastPathComponent)")
            return cached
        }
        do {
            let readStart = SourcePerfTrace.now
            SourcePerfTrace.event("browser.image.adapterCall.begin", "spine=\(index) href=\(url.lastPathComponent)")
            let response = try await resourceAdapter.response(for: url)
            SourcePerfTrace.event("browser.image.adapterCall.end", "spine=\(index) href=\(url.lastPathComponent) bytes=\(response.data.count)")
            SourcePerfTrace.record(
                "browser.image.resourceRead",
                "spine=\(index) bytes=\(response.data.count) url=\(url.lastPathComponent)",
                since: readStart,
                thresholdMs: 0
            )
            let decodeStart = SourcePerfTrace.now
            let imageData = response.data
            guard let image = await Task.detached(priority: .userInitiated, operation: {
                UIImage(data: imageData)
            }).value else {
                SourcePerfTrace.record(
                    "browser.image.decode",
                    "spine=\(index) result=miss bytes=\(response.data.count) url=\(url.lastPathComponent)",
                    since: decodeStart,
                    thresholdMs: 0
                )
                AppLogger.render("[BrowserLayout] loadImage: undecodable image spine=\(index) bytes=\(response.data.count) url=\(url.lastPathComponent)")
                return nil
            }
            SourcePerfTrace.record(
                "browser.image.decode",
                "spine=\(index) result=ok bytes=\(response.data.count) pixels=\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))",
                since: decodeStart,
                thresholdMs: 0
            )
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            imageCache.setObject(image, forKey: cacheKey, cost: max(1, cost))
            return image
        } catch {
            AppLogger.render("[BrowserLayout] loadImage: fetch failed spine=\(index) url=\(url.lastPathComponent) error=\(error)")
            return nil
        }
    }

    /// Publication request URL for one PUBLICATION-LOCAL image source
    /// (`data:` / `http(s)` never reach here — `OnlineImageLoader` owns those).
    ///
    /// The two local source kinds do NOT live in the same space and must not be
    /// resolved the same way:
    /// - a DOM source (`<img src>`, `<image xlink:href>`) is an href RELATIVE to
    ///   the chapter, and needs `resolveImageHref` + `resourceURL(for:)`;
    /// - a CSS source has already been rewritten to an ABSOLUTE
    ///   `reader-book://<id>/…` URL by `EPUBStyleResolver.rewriteResourceURLs`
    ///   before the stylesheet ever reaches us. Feeding that back through
    ///   `resourceURL(for:)` percent-encoded the whole URL into the path
    ///   (`reader-book://id/reader-book:/id/…`), so every stylesheet-declared
    ///   background 404'd inside the publication.
    ///   `EPUBAttributedStringBuilder.loadImage` already carried this same
    ///   split; the browser adapter was the copy that never got it.
    ///
    /// The map key stays the source string verbatim either way — that is what
    /// the box tree hands to `imageLoader`.
    private func requestURL(forSource src: String, chapterHref: String) -> URL? {
        if let url = URL(string: src), let scheme = url.scheme {
            guard scheme == resourceAdapter.customScheme else { return nil }
            return url
        }
        let resolved = EPUBStyleResolver.resolveImageHref(src, chapterHref: chapterHref)
        guard !resolved.isEmpty else { return nil }
        return resourceAdapter.resourceURL(for: resolved)
    }

    // MARK: - Fonts

    func prepareFonts(requests: Set<BrowserFontRequest>) async {
        await styleResolver.registerFontFaces(requests: Set(requests.map {
            ResolvedFontRequest(family: $0.family, weight: $0.weight, italic: $0.italic)
        }))
    }

    func fontResolver() -> BrowserFontResolver? {
        // Reuse the book-scoped font resolution cache while the registered font table
        // has not changed so consecutive chapters share resolved UIFont descriptors
        // instead of repeating CoreText descriptor matching across identical CSS cascades.
        let registered = styleResolver.registeredFonts
        let faceCount = registered.faces.count
        let variantCount = registered.variants.count
        let documentResolver: BrowserDocumentFontResolver
        if let cached = cachedBookFontResolver,
           cached.faceCount == faceCount,
           cached.variantCount == variantCount {
            documentResolver = cached.resolver
        } else {
            let fresh = BrowserDocumentFontResolver(capacity: 512) { @Sendable families, weight, italic, size in
                registered.resolve(families: families, weight: weight, italic: italic, size: size)
            }
            cachedBookFontResolver = (faceCount: faceCount, variantCount: variantCount, resolver: fresh)
            documentResolver = fresh
        }
        return { @Sendable families, weight, italic, size in
            documentResolver.resolve(families: families, weight: weight, italic: italic, size: size)
        }
    }
}
