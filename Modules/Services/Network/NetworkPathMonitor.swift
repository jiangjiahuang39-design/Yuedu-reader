import Combine
import Foundation
import Network

/// Whether the device is on a network that background work may use: Wi-Fi or wired, and
/// neither expensive (cellular, a personal hotspot) nor constrained (Low Data Mode).
/// Unified library 2d starts and pauses WebDAV indexing on it; the indexer's own session also
/// refuses expensive and constrained networks, so a request never slips through between an
/// update and its delivery.
@MainActor
protocol NetworkPathProviding: AnyObject {
    var allowsBackgroundWork: Bool { get }
    var allowsBackgroundWorkPublisher: AnyPublisher<Bool, Never> { get }
    /// Allows lightweight metadata/cover fills on both Wi-Fi and cellular, pausing only when
    /// offline or in Low Data Mode. Defaults to `allowsBackgroundWork` for existing test doubles.
    var allowsMetadataFill: Bool { get }
    var allowsMetadataFillPublisher: AnyPublisher<Bool, Never> { get }
}

extension NetworkPathProviding {
    var allowsMetadataFill: Bool { allowsBackgroundWork }
    var allowsMetadataFillPublisher: AnyPublisher<Bool, Never> { allowsBackgroundWorkPublisher }
}

@MainActor
final class NetworkPathMonitor: ObservableObject, NetworkPathProviding {
    static let shared = NetworkPathMonitor()

    @Published private(set) var allowsBackgroundWork = false
    var allowsBackgroundWorkPublisher: AnyPublisher<Bool, Never> { $allowsBackgroundWork.removeDuplicates().eraseToAnyPublisher() }

    @Published private(set) var allowsMetadataFill = false
    var allowsMetadataFillPublisher: AnyPublisher<Bool, Never> { $allowsMetadataFill.removeDuplicates().eraseToAnyPublisher() }

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.yuedu.networkPath", qos: .utility)
    private var started = false

    /// Starts on first use; the monitor then runs for the life of the app.
    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let allowedBackground = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            let allowedFill = path.status == .satisfied && !path.isConstrained
            Task { @MainActor in
                self?.allowsBackgroundWork = allowedBackground
                self?.allowsMetadataFill = allowedFill
            }
        }
        monitor.start(queue: queue)
    }
}
