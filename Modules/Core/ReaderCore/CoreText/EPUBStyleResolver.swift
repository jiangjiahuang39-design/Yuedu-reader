import YueduCoreText
import CoreGraphics
import UIKit
import ReadiumShared
import Foundation

/// Short-lived CSS resource cache shared by linked stylesheet and @import reads in one collection.
/// It coalesces concurrent reads and retains bytes only until that collection finishes.
actor EPUBCSSResourceDataCache {
    struct ReadResult: Sendable {
        let data: Data
        let path: String
    }

    private var cachedData: [String: Data] = [:]
    private var inFlight: [String: Task<Data, Error>] = [:]

    func read(_ url: URL, using provider: any BookResourceProvider) async throws -> ReadResult {
        let key = url.absoluteString
        if let data = cachedData[key] {
            AppLogger.parse("reader.css.resource href=\(url.path) path=cacheHit bytes=\(data.count)")
            return ReadResult(data: data, path: "cacheHit")
        }
        if let task = inFlight[key] {
            let data = try await task.value
            AppLogger.parse("reader.css.resource href=\(url.path) path=inFlightJoin bytes=\(data.count)")
            return ReadResult(data: data, path: "inFlightJoin")
        }

        let task = Task {
            try await provider.response(for: url).data
        }
        inFlight[key] = task
        do {
            let data = try await task.value
            cachedData[key] = data
            inFlight[key] = nil
            AppLogger.parse("reader.css.resource href=\(url.path) path=archiveRead bytes=\(data.count)")
            return ReadResult(data: data, path: "archiveRead")
        } catch {
            inFlight[key] = nil
            throw error
        }
    }
}

/// EPUB style resolver: encapsulates CSS @import inlining, @font-face fetching, and font registration logic.
/// Keeps CoreTextPageEngine focused on layout without directly handling CSS or font downloads.
@MainActor
final class EPUBStyleResolver {

    struct FontFaceDefinition: Sendable {
        let alias: String
        let weight: Int
        let italic: Bool
        let resolvedURL: String
        /// False when the face's `unicode-range` holds marks only: see `RegisteredFontFace.isPrimaryCandidate`.
        var coversText = true
    }

    struct OffMainStylesheetOutcome: Sendable {
        let cacheKey: String
        let result: ProcessedStylesheet
        let fontFaces: [FontFaceDefinition]
        let skippedFontFaces: Int
    }

    struct RegisteredFontFace {
        let alias: String
        let familyName: String
        let postScriptName: String
        var weight: Int = 400
        var isItalic: Bool = false
        /// False for a face its `@font-face` limits, by `unicode-range`, to marks: characters
        /// that include neither the space nor any letter, kana, Han or hangul
        /// (`unicodeRangeCoversText`). CSS Fonts 4 §5.2: a face whose range leaves out the
        /// space is not the "first available font", the one a line's height and a ruby's size
        /// are measured from. 草枕 embeds a seven-glyph font for dashes (`unicode-range:
        /// U+2013-2016`) and lists it first in `font-family`; taken as the primary font, its
        /// metrics set every line of the book.
        ///
        /// Narrower than the rule: a subset of a text face (`U+4E00-9FFF`, no space) stays a
        /// primary candidate. A font cascade draws a character in a later font only when the
        /// earlier ones lack it, so moving such a face behind the next family would stop it
        /// drawing anything that family also has.
        var isPrimaryCandidate = true
    }

    private let resourceProvider: any BookResourceProvider
    private let fontRegistrationService: any FontRegistrationServicing
    /// Short per-instance identifier used to distinguish shared vs independent resolver paths.
    private let diagnosticID = String(UUID().uuidString.prefix(8))
    /// Representative face per alias (the first registered), used for CSS `font-family` rewriting.
    private(set) var registeredFontFaces: [String: RegisteredFontFace] = [:]
    /// Every registered variant per alias — one entry per `@font-face` weight/style. Lets resolution
    /// pick the closest match instead of collapsing a multi-face family (separate light / bold /
    /// italic `@font-face` blocks) down to whichever happened to register first.
    private(set) var registeredFontVariants: [String: [RegisteredFontFace]] = [:]
    private var registeredFontFileURLs: [String: URL] = [:]
    private var registeredFontAssets: [String: FontRegistrationResult] = [:]
    private var pendingFontFaces: [String: [FontFaceDefinition]] = [:]
    private var failedFontResourceURLs: Set<String> = []
    struct ProcessedStylesheet: Sendable {
        let text: String
        let diagnostics: [String]
    }
    private var processedStylesheetCache: [String: ProcessedStylesheet] = [:]
    private var inFlightStylesheetTasks: [String: Task<OffMainStylesheetOutcome, Never>] = [:]

    actor StylesheetOffMainCoordinator {
        private var cachedOutcomes: [String: OffMainStylesheetOutcome] = [:]
        private var inFlightTasks: [String: Task<OffMainStylesheetOutcome, Never>] = [:]

        func cachedOutcome(forCacheKey cacheKey: String) -> OffMainStylesheetOutcome? {
            cachedOutcomes[cacheKey]
        }

        func process(
            _ cssText: String,
            cssHref: String,
            chapterHref: String,
            cacheIdentity: String? = nil,
            resourceProvider: any BookResourceProvider,
            resourceDataCache: EPUBCSSResourceDataCache
        ) async -> OffMainStylesheetOutcome {
            let cacheKey = cacheIdentity.map { "authored:\($0)" }
                ?? (cssHref.isEmpty ? "inline:\(chapterHref)" : cssHref)
            if let cached = cachedOutcomes[cacheKey] {
                return cached
            }
            if let existing = inFlightTasks[cacheKey] {
                return await existing.value
            }
            let task = Task.detached(priority: .userInitiated) {
                await EPUBStyleResolver.processStylesheetOffMain(
                    cssText,
                    cssHref: cssHref,
                    chapterHref: chapterHref,
                    cacheIdentity: cacheIdentity,
                    resourceProvider: resourceProvider,
                    resourceDataCache: resourceDataCache
                )
            }
            inFlightTasks[cacheKey] = task
            let outcome = await task.value
            cachedOutcomes[cacheKey] = outcome
            inFlightTasks[cacheKey] = nil
            return outcome
        }
    }

    nonisolated let offMainCoordinator = StylesheetOffMainCoordinator()

    init(
        resourceProvider: any BookResourceProvider,
        fontRegistrationService: any FontRegistrationServicing
    ) {
        self.resourceProvider = resourceProvider
        self.fontRegistrationService = fontRegistrationService
    }

    nonisolated func cleanupFontFiles() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let service = self.fontRegistrationService
            for url in self.registeredFontFileURLs.values {
                service.cleanupTemporaryFile(at: url)
            }
        }
    }

    // MARK: - Main Entry Point

    func processStylesheet(_ cssText: String, cssHref: String, chapterHref: String) async -> String {
        await processStylesheetResult(cssText, cssHref: cssHref, chapterHref: chapterHref).text
    }

    /// Identity is independent of the URL base. Authored inline style nodes
    /// need distinct cache entries while Current keeps its historical key.
    func processStylesheetResult(
        _ cssText: String, cssHref: String, chapterHref: String, cacheIdentity: String? = nil
    ) async -> ProcessedStylesheet {
        let cacheKey = cacheIdentity.map { "authored:\($0)" }
            ?? (cssHref.isEmpty ? "inline:\(chapterHref)" : cssHref)
        if let cached = processedStylesheetCache[cacheKey] {
            return cached
        }

        if let existing = inFlightStylesheetTasks[cacheKey] {
            let outcome = await existing.value
            return outcome.result
        }

        let start = SourcePerfTrace.now
        let coordinator = offMainCoordinator
        let provider = resourceProvider
        // This legacy single-stylesheet entry point also needs a cache instance.
        // Its lifetime is limited to this processing task; collection-based ingestion
        // supplies one shared instance across all linked stylesheets and @imports.
        let resourceDataCache = EPUBCSSResourceDataCache()
        let task = Task { @MainActor in
            await coordinator.process(
                cssText,
                cssHref: cssHref,
                chapterHref: chapterHref,
                cacheIdentity: cacheIdentity,
                resourceProvider: provider,
                resourceDataCache: resourceDataCache
            )
        }
        inFlightStylesheetTasks[cacheKey] = task
        let outcome = await task.value
        inFlightStylesheetTasks.removeValue(forKey: cacheKey)
        SourcePerfTrace.record("reader.css.process", "chars=\(cssText.utf16.count)", since: start, thresholdMs: 20)
        commitProcessedStylesheet(outcome)
        return outcome.result
    }

    func cachedProcessedStylesheet(forCacheKey cacheKey: String) -> ProcessedStylesheet? {
        processedStylesheetCache[cacheKey]
    }

    func commitProcessedStylesheet(_ outcome: OffMainStylesheetOutcome) {
        if processedStylesheetCache[outcome.cacheKey] != nil {
            return
        }
        if outcome.skippedFontFaces > 0 {
            AppLogger.parse("[EPUBStyleResolver] skipped \(outcome.skippedFontFaces) font faces without a family or publication URL")
        }
        if !outcome.fontFaces.isEmpty {
            AppLogger.parse("[EPUBStyleResolver] resolver=\(diagnosticID) css=\(outcome.cacheKey) discovered font faces: \(outcome.fontFaces.map { $0.alias })")
        }
        for fontFace in outcome.fontFaces {
            let definitions = pendingFontFaces[fontFace.alias] ?? []
            if !definitions.contains(where: {
                $0.weight == fontFace.weight
                    && $0.italic == fontFace.italic
                    && $0.resolvedURL == fontFace.resolvedURL
            }) {
                pendingFontFaces[fontFace.alias, default: []].append(fontFace)
            }
        }
        processedStylesheetCache[outcome.cacheKey] = outcome.result
    }

    nonisolated static func processStylesheetOffMain(
        _ cssText: String,
        cssHref: String,
        chapterHref: String,
        cacheIdentity: String? = nil,
        resourceProvider: any BookResourceProvider,
        resourceDataCache: EPUBCSSResourceDataCache
    ) async -> OffMainStylesheetOutcome {
        let cacheKey = cacheIdentity.map { "authored:\($0)" }
            ?? (cssHref.isEmpty ? "inline:\(chapterHref)" : cssHref)
        var diagnostics: [String] = []
        let importStarted = ProcessInfo.processInfo.systemUptime
        let withImports = await inlineLocalImports(
            from: cssText,
            cssHref: cssHref,
            chapterHref: chapterHref,
            visited: [cssHref],
            resourceProvider: resourceProvider,
            resourceDataCache: resourceDataCache,
            diagnostics: &diagnostics
        )
        let importMs = Int(((ProcessInfo.processInfo.systemUptime - importStarted) * 1000).rounded())
        let transformStarted = ProcessInfo.processInfo.systemUptime
        let transformed = transformStylesheet(
            withImports,
            cssHref: cssHref,
            chapterHref: chapterHref,
            resourceProvider: resourceProvider
        )
        let transformMs = Int(((ProcessInfo.processInfo.systemUptime - transformStarted) * 1000).rounded())
        AppLogger.parse("reader.css.transform key=\(cacheKey) inputChars=\(cssText.utf16.count) expandedChars=\(withImports.utf16.count) outputChars=\(transformed.processed.utf16.count) importMs=\(importMs) transformMs=\(transformMs) fontFaces=\(transformed.fontFaces.count)")
        let result = ProcessedStylesheet(text: transformed.processed, diagnostics: diagnostics)
        return OffMainStylesheetOutcome(
            cacheKey: cacheKey,
            result: result,
            fontFaces: transformed.fontFaces,
            skippedFontFaces: transformed.skippedFontFaces
        )
    }

    /// Browser-style lazy font loading: stylesheet parsing only records `@font-face` descriptors.
    /// Once cascade matching has produced the chapter AST, fetch and register the families that the
    /// chapter actually references. Local publication resources are immutable, so failed URLs are
    /// negatively cached for the lifetime of this resolver.
    func registerFontFaces(requests: Set<ResolvedFontRequest>) async {
        for request in requests.sorted(by: Self.fontRequestSort) {            let alias = Self.normalizeFontName(request.family)
            guard !alias.isEmpty else { continue }

            let definitions = (pendingFontFaces[alias] ?? []).sorted {
                Self.fontMatchScore(weight: $0.weight, italic: $0.italic, request: request)
                    < Self.fontMatchScore(weight: $1.weight, italic: $1.italic, request: request)
            }
            guard !definitions.isEmpty else { continue }

            var registeredScore = (registeredFontVariants[alias] ?? []).map {
                Self.fontMatchScore(weight: $0.weight, italic: $0.isItalic, request: request)
            }.min()

            for fontFace in definitions {
                let candidateScore = Self.fontMatchScore(
                    weight: fontFace.weight,
                    italic: fontFace.italic,
                    request: request
                )
                if let registeredScore, registeredScore <= candidateScore {
                    break
                }
                guard !failedFontResourceURLs.contains(fontFace.resolvedURL),
                      let fontURL = URL(string: fontFace.resolvedURL),
                      resourceProvider.resourceAvailability(for: fontURL) != false
                else {
                    failedFontResourceURLs.insert(fontFace.resolvedURL)
                    continue
                }

                let registeredFont: FontRegistrationResult
                if let cached = registeredFontAssets[fontFace.resolvedURL] {
                    registeredFont = cached
                } else {
                    let variantDetail = "\(alias)|\(fontFace.weight)|\(fontFace.italic ? "i" : "n")"
                    let response = try? await SourcePerfTrace.spanAsync(
                        "epub.font.fetch",
                        variantDetail
                    ) {
                        try await resourceProvider.response(for: fontURL)
                    }
                    guard let response else {
                        failedFontResourceURLs.insert(fontFace.resolvedURL)
                        AppLogger.parse("[EPUBStyleResolver] font resource FAILED alias=\(variantDetail)")
                        continue
                    }
                    let assetKey = Self.fontAssetKey(for: fontFace.resolvedURL)
                    let result = SourcePerfTrace.span(
                        "epub.font.register",
                        variantDetail
                    ) {
                        fontRegistrationService.registerFont(
                            data: response.data,
                            alias: assetKey,
                            existingTempURL: registeredFontFileURLs[fontFace.resolvedURL]
                        )
                    }
                    guard let result else {
                        failedFontResourceURLs.insert(fontFace.resolvedURL)
                        AppLogger.parse("[EPUBStyleResolver] font registration FAILED alias=\(variantDetail)")
                        continue
                    }
                    registeredFontAssets[fontFace.resolvedURL] = result
                    if let tempFileURL = result.tempFileURL {
                        registeredFontFileURLs[fontFace.resolvedURL] = tempFileURL
                    }
                    registeredFont = result
                }

                let face = RegisteredFontFace(
                    alias: alias,
                    familyName: registeredFont.familyName,
                    postScriptName: registeredFont.postScriptName,
                    weight: fontFace.weight,
                    isItalic: fontFace.italic,
                    isPrimaryCandidate: fontFace.coversText
                )
                if !(registeredFontVariants[alias] ?? []).contains(where: {
                    $0.weight == face.weight && $0.isItalic == face.isItalic
                }) {
                    registeredFontVariants[alias, default: []].append(face)
                }
                if registeredFontFaces[alias] == nil {
                    registeredFontFaces[alias] = face
                }
                registeredScore = candidateScore
                AppLogger.parse("[EPUBStyleResolver] registered font alias=\(alias) weight=\(fontFace.weight) italic=\(fontFace.italic) -> family=\(registeredFont.familyName) ps=\(registeredFont.postScriptName)")
                break
            }
        }
    }

    /// Preserves eager preparation for direct, pre-migration corpus diagnostics.
    /// Production Browser admission passes its computed-style demand to
    /// registerFontFaces instead; rejected chapters never prepare Browser fonts.
    func registerAllPendingFontFaces() async {
        let aliases = Array(pendingFontFaces.keys)
        var requests = Set<ResolvedFontRequest>()
        for alias in aliases {
            requests.insert(ResolvedFontRequest(family: alias, weight: 400, italic: false))
            requests.insert(ResolvedFontRequest(family: alias, weight: 700, italic: false))
        }
        await registerFontFaces(requests: requests)
    }

    /// The faces registered so far, as a value any thread may resolve from — the only way
    /// fonts are resolved. Browser layout and the CoreText renderer both resolve off the main
    /// thread: a chapter takes this after its requested faces are registered, while other
    /// chapters keep registering on the main actor without touching what it reads.
    var registeredFonts: RegisteredFonts {
        RegisteredFonts(faces: registeredFontFaces, variants: registeredFontVariants)
    }

    struct RegisteredFonts: @unchecked Sendable {
        let faces: [String: RegisteredFontFace]
        let variants: [String: [RegisteredFontFace]]

        nonisolated func resolve(families: [String], weight: Int, italic: Bool, size: CGFloat) -> UIFont? {
            let normalizedFamilies = families
                .map(EPUBStyleResolver.normalizeFontName)
                .filter { !$0.isEmpty }
            // No CSS font-family means "use the reader default", not a failed embedded
            // font lookup. Logging this normal path produced hundreds of false ERROR
            // entries per chapter in exported diagnostics.
            guard !normalizedFamilies.isEmpty else { return nil }

            // CSS font-family is a glyph fallback list, not just a search for the
            // first installed name. Resolve aliases before building the cascade so
            // subset EPUB faces can hand missing characters to the next authored face.
            var rangedOnly: [UIFont] = []
            var fonts = families.compactMap { authoredName -> UIFont? in
                let family = EPUBStyleResolver.normalizeFontName(authoredName)
                guard !family.isEmpty else { return nil }
                let baseFont: UIFont?
                let face = bestVariant(for: family, weight: weight, italic: italic)
                if let face {
                    baseFont = UIFont(name: face.postScriptName, size: size)
                        ?? UIFont(name: face.familyName, size: size)
                } else {
                    let name = authoredName.trimmingCharacters(in:
                        .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    baseFont = UIFont(name: name, size: size)
                }
                guard var font = baseFont else { return nil }
                if weight >= 600 {
                    font = UserReaderFontResolver.boldVersion(of: font, size: size)
                }
                if italic {
                    var traits = font.fontDescriptor.symbolicTraits
                    traits.insert(.traitItalic)
                    if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                        font = UIFont(descriptor: descriptor, size: size)
                    } else {
                        font = HTMLAttributedStringBuilder.synthesizedObliqueFont(from: font)
                    }
                }
                if face?.isPrimaryCandidate == false {
                    rangedOnly.append(font)
                    return nil
                }
                return font
            }
            // A face limited to marks follows the first font that is not: that one is the
            // primary font, whose metrics the line takes. The limited face then supplies the
            // characters the primary lacks. (Its marks that the primary also has are drawn by
            // the primary: a cascade list has no way to prefer a later font for some characters.)
            fonts.insert(contentsOf: rangedOnly, at: min(1, fonts.count))
            guard let primary = fonts.first else { return nil }
            let descriptor = primary.fontDescriptor.addingAttributes([
                .cascadeList: fonts.dropFirst().map(\.fontDescriptor)
            ])
            return ReaderFontCascade.preservingPrimary(
                UIFont(descriptor: descriptor, size: size), size: size, isBoldRequested: weight >= 600
            )
        }

        /// Picks the registered variant closest to the requested weight/style — weight distance first,
        /// then a style (italic) tiebreak. With one registered face this just returns it; with several
        /// (separate light / bold / italic `@font-face` blocks) it returns the right file instead of
        /// whichever registered first.
        private nonisolated func bestVariant(for family: String, weight: Int, italic: Bool) -> RegisteredFontFace? {
            let candidates: [RegisteredFontFace]
            if let direct = variants[family], !direct.isEmpty {
                candidates = direct
            } else {
                candidates = variants.values.flatMap { $0 }.filter {
                    EPUBStyleResolver.normalizeFontName($0.familyName) == family
                        || EPUBStyleResolver.normalizeFontName($0.postScriptName) == family
                }
            }
            guard !candidates.isEmpty else {
                // Fall back to the legacy representative-face map if variants weren't recorded.
                return faces[family]
                    ?? faces.values.first {
                        EPUBStyleResolver.normalizeFontName($0.familyName) == family
                            || EPUBStyleResolver.normalizeFontName($0.postScriptName) == family
                    }
            }
            return candidates.min { lhs, rhs in
                let l = (abs(lhs.weight - weight), lhs.isItalic == italic ? 0 : 1)
                let r = (abs(rhs.weight - weight), rhs.isItalic == italic ? 0 : 1)
                return l.0 != r.0 ? l.0 < r.0 : l.1 < r.1
            }
        }
    }

    // MARK: - Static EPUB Path Resolution (shared externally)

    /// Resolves an HTML img src (possibly relative) to an absolute EPUB path relative to the chapter href.
    /// Absolute URLs of any scheme (http, data, reader-book, …) pass through unchanged.
    nonisolated static func resolveImageHref(_ src: String, chapterHref: String) -> String {
        guard !src.isEmpty,
              !src.contains("://"),
              !src.hasPrefix("data:") else { return src }
        if src.hasPrefix("/") { return String(src.dropFirst()) }

        let dir = (chapterHref as NSString).deletingLastPathComponent
        let combined = dir.isEmpty ? src : dir + "/" + src

        var stack: [String] = []
        for seg in combined.components(separatedBy: "/") {
            switch seg {
            case "", ".": break
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(seg)
            }
        }
        return stack.joined(separator: "/")
    }

    nonisolated static func resolveCSSHref(_ href: String, cssHref: String, chapterHref: String) -> String {
        cssHref.isEmpty
            ? resolveImageHref(href, chapterHref: chapterHref)
            : resolveCSSRelativePath(href, cssHref: cssHref)
    }

    nonisolated static func resolveCSSRelativePath(_ href: String, cssHref: String) -> String {
        guard !href.isEmpty,
              !href.hasPrefix("http://"),
              !href.hasPrefix("https://"),
              !href.hasPrefix("data:") else { return href }
        if href.hasPrefix("/") { return String(href.dropFirst()) }

        let dir = (cssHref as NSString).deletingLastPathComponent
        let combined = dir.isEmpty ? href : dir + "/" + href
        var stack: [String] = []
        for segment in combined.components(separatedBy: "/") {
            switch segment {
            case "", ".": break
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(segment)
            }
        }
        return stack.joined(separator: "/")
    }

    nonisolated static func normalizeFontName(_ name: String) -> String {
        name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            .lowercased()
    }

    private static func fontRequestSort(
        _ lhs: ResolvedFontRequest,
        _ rhs: ResolvedFontRequest
    ) -> Bool {
        let leftFamily = normalizeFontName(lhs.family)
        let rightFamily = normalizeFontName(rhs.family)
        if leftFamily != rightFamily { return leftFamily < rightFamily }
        if lhs.weight != rhs.weight { return lhs.weight < rhs.weight }
        return lhs.italic == false && rhs.italic == true
    }

    private static func fontMatchScore(
        weight: Int,
        italic: Bool,
        request: ResolvedFontRequest
    ) -> Int {
        abs(weight - request.weight) * 2 + (italic == request.italic ? 0 : 1)
    }

    /// Stable publication-resource identity for the temporary file name. Descriptor aliases are
    /// deliberately excluded because several aliases may point at the same underlying font asset.
    private static func fontAssetKey(for resolvedURL: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in resolvedURL.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "asset-\(String(hash, radix: 16))"
    }

    // MARK: - Private CSS Helpers

    private nonisolated static func inlineLocalImports(
        from cssText: String,
        cssHref: String,
        chapterHref: String,
        visited: Set<String>,
        resourceProvider: any BookResourceProvider,
        resourceDataCache: EPUBCSSResourceDataCache,
        diagnostics: inout [String]
    ) async -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"@import\s+(?:url\()?['"]?([^'")]+)['"]?\)?\s*;"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText

        for match in matches.reversed() {
            let rawHref = nsCSS.substring(with: match.range(at: 1))
            if rawHref.hasPrefix("http://") || rawHref.hasPrefix("https://") {
                AppLogger.parse("[EPUBStyleResolver] ignoring remote @import \(rawHref)")
                diagnostics.append("remote @import rejected: \(rawHref)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }

            let resolved = Self.resolveCSSHref(rawHref, cssHref: cssHref, chapterHref: chapterHref)
            if visited.contains(resolved) {
                diagnostics.append("cyclic @import rejected: \(resolved)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }

            let importReadStarted = ProcessInfo.processInfo.systemUptime
            let importedData: Data
            let imported: String
            do {
                let readResult = try await resourceDataCache.read(
                    resourceProvider.resourceURL(for: resolved), using: resourceProvider
                )
                importedData = readResult.data
                guard let decoded = String(data: importedData, encoding: .utf8) else {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                imported = decoded
            } catch {
                AppLogger.parse("[EPUBStyleResolver] local @import FAILED \(resolved)")
                diagnostics.append("local @import load failed: \(resolved)")
                result = (result as NSString).replacingCharacters(in: match.range, with: "")
                continue
            }
            let importReadMs = Int(((ProcessInfo.processInfo.systemUptime - importReadStarted) * 1000).rounded())
            AppLogger.parse("reader.css.import href=\(resolved) bytes=\(importedData.count) readDecodeMs=\(importReadMs)")

            let inlined = await inlineLocalImports(
                from: imported,
                cssHref: resolved,
                chapterHref: chapterHref,
                visited: visited.union([resolved]),
                resourceProvider: resourceProvider,
                resourceDataCache: resourceDataCache,
                diagnostics: &diagnostics
            )
            result = (result as NSString).replacingCharacters(in: match.range, with: inlined)
        }

        return result
    }

    private nonisolated static func transformStylesheet(
        _ cssText: String,
        cssHref: String,
        chapterHref: String,
        resourceProvider: any BookResourceProvider
    ) -> (processed: String, fontFaces: [FontFaceDefinition], skippedFontFaces: Int) {
        let (fontFaces, skipped) = extractFontFaces(
            from: cssText,
            cssHref: cssHref,
            chapterHref: chapterHref,
            resourceProvider: resourceProvider
        )
        let stripped = stripFontFaceBlocks(from: cssText)
        let processed = rewriteResourceURLs(
            in: stripped,
            cssHref: cssHref,
            resourceProvider: resourceProvider
        )
        return (processed, fontFaces, skipped)
    }

    private nonisolated static func rewriteResourceURLs(
        in cssText: String,
        cssHref: String,
        resourceProvider: any BookResourceProvider
    ) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"url\(\s*['"]?([^'")]+)['"]?\s*\)"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText
        for match in matches.reversed() {
            let rawHref = nsCSS.substring(with: match.range(at: 1))
            if rawHref.hasPrefix("data:") || rawHref.hasPrefix("http://") || rawHref.hasPrefix("https://") {
                continue
            }
            let resolved = resolveCSSRelativePath(rawHref, cssHref: cssHref)
            let absolute = resourceProvider.resourceURL(for: resolved).absoluteString
            result = (result as NSString).replacingCharacters(in: match.range(at: 1), with: absolute)
        }
        return result
    }

    private nonisolated static let faceBlock = try! NSRegularExpression(
        pattern: #"@font-face\s*\{.*?\}"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    private nonisolated static let faceFamily = try! NSRegularExpression(
        pattern: #"font-family\s*:\s*['"]?([^;'"}]+)['"]?"#, options: [.caseInsensitive])
    // End at a descriptor boundary, not a semicolon inside a quoted string or url(...).
    private nonisolated static let faceSource = try! NSRegularExpression(
        pattern: #"(?:^|[;{])\s*src\s*:\s*((?:[^;}'"(]|\([^)]*\)|'[^']*'|"[^"]*")+)"#,
        options: [.caseInsensitive])
    private nonisolated static let faceURL = try! NSRegularExpression(
        pattern: #"\burl\(\s*(?:"([^"]+)"|'([^']+)'|([^'"()]+?))\s*\)"#, options: [.caseInsensitive])
    private nonisolated static let cssComments = try! NSRegularExpression(pattern: #"/\*.*?\*/"#, options: [.dotMatchesLineSeparators])

    private nonisolated static func extractFontFaces(
        from cssText: String,
        cssHref: String,
        chapterHref: String,
        resourceProvider: any BookResourceProvider
    ) -> ([FontFaceDefinition], Int) {
        var skipped = 0
        let nsCSS = cssText as NSString
        let faces: [FontFaceDefinition] = faceBlock.matches(
            in: cssText, range: NSRange(location: 0, length: nsCSS.length)
        ).compactMap { match in
            let rawBlock = nsCSS.substring(with: match.range)
            let block = Self.cssComments.stringByReplacingMatches(in: rawBlock, range: NSRange(rawBlock.startIndex..., in: rawBlock), withTemplate: " ")
            let nsBlock = block as NSString
            guard
                let familyMatch = Self.faceFamily.firstMatch(
                    in: block, range: NSRange(location: 0, length: nsBlock.length)
                ),
                let srcMatch = Self.faceSource.firstMatch(
                    in: block, range: NSRange(location: 0, length: nsBlock.length)
                )
            else {
                skipped += 1
                return nil
            }
            let alias = Self.normalizeFontName(nsBlock.substring(with: familyMatch.range(at: 1)))
            // local(...) is not a publication resource. Accept the first book URL,
            // never translate file:, res:, network or data: alternatives into ZIP paths.
            let candidates = Self.faceURL.matches(in: block, range: srcMatch.range(at: 1))
            guard let rawURL = candidates.lazy.compactMap({ candidate -> String? in
                guard let group = (1...3).first(where: { candidate.range(at: $0).location != NSNotFound }) else { return nil }
                let href = nsBlock.substring(with: candidate.range(at: group)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !href.isEmpty, !href.hasPrefix("//"), URLComponents(string: href)?.scheme == nil else { return nil }
                return href
            }).first else { skipped += 1; return nil }
            let resolvedHref = Self.resolveCSSHref(rawURL, cssHref: cssHref, chapterHref: chapterHref)
            let resolvedURL = resourceProvider.resourceURL(for: resolvedHref).absoluteString
            let weight = Self.fontDescriptorValue(in: block, property: "font-weight").map(Self.cssFontWeightValue) ?? 400
            let style = Self.fontDescriptorValue(in: block, property: "font-style") ?? "normal"
            let italic = style == "italic" || style == "oblique"
            return alias.isEmpty ? nil : FontFaceDefinition(
                alias: alias,
                weight: weight,
                italic: italic,
                resolvedURL: resolvedURL,
                coversText: Self.unicodeRangeDescriptor(in: block).map(Self.unicodeRangeCoversText) ?? true
            )
        }
        return (faces, skipped)
    }

    /// The `unicode-range` descriptor of an `@font-face` block, lowercased; nil when it has none.
    private nonisolated static func unicodeRangeDescriptor(in block: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"unicode-range\s*:\s*([^;}]+)"#, options: [.caseInsensitive])
        else { return nil }
        let ns = block as NSString
        guard let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// Whether a `unicode-range` descriptor's value (`U+26`, `U+0-7F`, `U+4??`, comma-separated,
    /// lowercased) includes the space, a Latin letter, kana, Han or hangul: text, not marks
    /// alone. A value that does not parse limits nothing.
    nonisolated static func unicodeRangeCoversText(_ value: String) -> Bool {
        let text: [ClosedRange<UInt32>] = [0x20...0x20, 0x41...0x5A, 0x61...0x7A, 0x3041...0x30FF,
                                           0x3400...0x9FFF, 0xAC00...0xD7AF]
        var parsedAny = false
        for item in value.split(separator: ",") {
            let token = item.trimmingCharacters(in: .whitespaces)
            guard token.hasPrefix("u+") else { continue }
            let body = token.dropFirst(2)
            let bounds: (UInt32, UInt32)?
            if body.contains("?") {
                let low = UInt32(body.replacingOccurrences(of: "?", with: "0"), radix: 16)
                let high = UInt32(body.replacingOccurrences(of: "?", with: "f"), radix: 16)
                bounds = low.flatMap { low in high.map { (low, $0) } }
            } else {
                let parts = body.split(separator: "-", omittingEmptySubsequences: false)
                let low = parts.first.flatMap { UInt32($0, radix: 16) }
                let high = parts.count > 1 ? UInt32(parts[1], radix: 16) : low
                bounds = low.flatMap { low in high.map { (low, $0) } }
            }
            guard let bounds else { continue }
            parsedAny = true
            if text.contains(where: { $0.lowerBound <= bounds.1 && bounds.0 <= $0.upperBound }) { return true }
        }
        return !parsedAny
    }

    /// Reads a single descriptor value (e.g. `font-weight: 700`) from an `@font-face` block, lowercased.
    private nonisolated static func fontDescriptorValue(in block: String, property: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\(property)\\s*:\\s*([a-z0-9]+)",
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = block as NSString
        guard let match = regex.firstMatch(in: block, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1)).lowercased()
    }

    /// Maps a CSS `font-weight` keyword/number to a numeric weight (100–900). `@font-face` descriptors
    /// only carry absolute values, so `bolder`/`lighter` are treated as bold/normal.
    private nonisolated static func cssFontWeightValue(_ raw: String) -> Int {
        switch raw {
        case "normal", "lighter": return 400
        case "bold", "bolder": return 700
        default: return Int(raw).map { min(900, max(100, $0)) } ?? 400
        }
    }

    private nonisolated static func stripFontFaceBlocks(from cssText: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"@font-face\s*\{.*?\}"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return cssText
        }
        return regex.stringByReplacingMatches(
            in: cssText,
            range: NSRange(location: 0, length: (cssText as NSString).length),
            withTemplate: ""
        )
    }

    private func rewriteFontFamilies(in cssText: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"font-family\s*:\s*([^;}{]+)"#,
            options: [.caseInsensitive]
        ) else {
            return cssText
        }

        let nsCSS = cssText as NSString
        let matches = regex.matches(in: cssText, range: NSRange(location: 0, length: nsCSS.length))
        var result = cssText
        for match in matches.reversed() {
            let familyList = nsCSS.substring(with: match.range(at: 1))
            let rewritten = familyList
                .split(separator: ",", omittingEmptySubsequences: false)
                .map { part in
                    let normalized = Self.normalizeFontName(String(part))
                    if let registered = registeredFontFaces[normalized] {
                        return "\"\(registered.familyName)\""
                    }
                    return String(part).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .joined(separator: ", ")
            result = (result as NSString).replacingCharacters(in: match.range(at: 1), with: rewritten)
        }
        return result
    }

    private func fontCascadeDescriptors(size: CGFloat) -> [UIFontDescriptor] {
        ReaderFontCascade.descriptors(size: size)
    }

    private func addFontFallbacks(to font: UIFont, size: CGFloat) -> UIFont {
        ReaderFontCascade.preservingPrimary(font, size: size)
    }
}
