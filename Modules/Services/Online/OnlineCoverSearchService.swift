import Foundation

/// External web cover search (推書君 / 一片書喽) disabled in personal edition.
/// Book-source cover search remains available via `ChangeCoverView` and `BookSourceFillProvider`.
enum OnlineCoverSearchService {

    struct Result: Equatable {
        let coverUrl: String
        /// The site the cover came from, shown under the thumbnail.
        let providerName: String
    }

    static func searchCovers(name: String, author: String, session: URLSession = .trusting) async -> [Result] {
        []
    }
}
