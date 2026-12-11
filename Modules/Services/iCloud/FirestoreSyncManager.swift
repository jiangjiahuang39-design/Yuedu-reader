import Combine
import Foundation
import UIKit

@MainActor
final class FirestoreSyncManager: ObservableObject {
    static let shared = FirestoreSyncManager()

    enum SyncState: Equatable {
        case idle
        case syncing
        case synced(Date)
        case failed(String)
    }

    @Published private(set) var state: SyncState = .idle
    static let dataSyncEnabled = false

    private init() {}

    var statusTitle: String {
        switch state {
        case .idle:
            return localized("尚未同步")
        case .syncing:
            return localized("同步中…")
        case .synced(let date):
            return localized("已同步 ") + date.formatted(date: .omitted, time: .shortened)
        case .failed(let message):
            return localized("同步失敗：") + message
        }
    }

    var lastSyncDate: Date? { nil }

    func bind(bookStore: BookStore) {}
    func syncAfterSignIn() async {}

    func adoptRestoredLocalData() async {
        BookSourceStore.shared.reloadFromDisk()
        ReplaceRuleStore.shared.reloadFromDisk()
        AppLogger.sync("adopt: reloaded local stores from restored files", level: .notice)
    }

    func resetLocalSyncState() {}
    func upsertCurrentProfile(provider: String? = nil) async throws {}

    func uploadAvatar(data: Data) async throws -> URL {
        throw AuthFlowError.missingFirebaseUser
    }

    func scheduleReadingPositionPush(_ position: CoreTextReadingPosition, for bookId: String, textVersion: Int? = nil) {}
    func deleteRemoteData(uid: String) async throws {}
}

struct FirestoreSyncRecord<Value> {
    var id: String
    var value: Value?
    var updatedAt: Date
    var deleted: Bool
}

struct SyncShadowEntry: Codable, Equatable {
    var updatedAt: Date
    var hash: String
    var deleted: Bool
}

enum FirestoreSyncMerge {
    /// Last-write-wins merge that understands tombstones in both directions.
    /// Returns the resolved values plus an updated shadow (per-id timestamp/hash/deleted).
    static func merge<Value>(
        local: [Value],
        remote: [FirestoreSyncRecord<Value>],
        shadow: [String: SyncShadowEntry],
        id: (Value) -> String,
        hash: (Value) -> String,
        fallbackUpdatedAt: (Value) -> Date
    ) -> (values: [Value], shadow: [String: SyncShadowEntry]) {
        var orderedIDs: [String] = []
        let totalCount = max(local.count, shadow.count)
        var valuesByID: [String: Value] = .init(minimumCapacity: totalCount)
        var newShadow: [String: SyncShadowEntry] = .init(minimumCapacity: max(totalCount, remote.count))

        // Carry forward tombstones we already know about (local deletions, possibly not pushed yet).
        for (sid, entry) in shadow where entry.deleted {
            newShadow[sid] = entry
        }

        // Seed with local values.
        for value in local {
            let valueID = id(value)
            orderedIDs.append(valueID)
            valuesByID[valueID] = value
            let updatedAt = shadow[valueID]?.updatedAt ?? fallbackUpdatedAt(value)
            newShadow[valueID] = SyncShadowEntry(updatedAt: updatedAt, hash: hash(value), deleted: false)
        }

        for record in remote {
            let localEntry = newShadow[record.id]

            if record.deleted {
                // Remote deletion wins unless we have a strictly newer local edit.
                if let localEntry, !localEntry.deleted, localEntry.updatedAt > record.updatedAt {
                    continue
                }
                valuesByID[record.id] = nil
                newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: "", deleted: true)
                continue
            }

            guard let value = record.value else { continue }

            if let localEntry {
                // We already have (or previously tombstoned) this id locally.
                if record.updatedAt >= localEntry.updatedAt {
                    if localEntry.deleted {
                        orderedIDs.append(record.id)
                    }
                    valuesByID[record.id] = value
                    newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: hash(value), deleted: false)
                }
            } else {
                // Brand new remote item.
                orderedIDs.append(record.id)
                valuesByID[record.id] = value
                newShadow[record.id] = SyncShadowEntry(updatedAt: record.updatedAt, hash: hash(value), deleted: false)
            }
        }

        let values = orderedIDs.compactMap { valuesByID[$0] }
        return (values, newShadow)
    }
}

enum SyncShadowStore {
    private static let prefix = "yd_firestore_shadow_"

    static func load(_ collection: String, defaults: UserDefaults = .standard) -> [String: SyncShadowEntry] {
        guard let data = defaults.data(forKey: prefix + collection),
              let decoded = try? JSONDecoder().decode([String: SyncShadowEntry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func save(_ collection: String, _ entries: [String: SyncShadowEntry], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: prefix + collection)
    }

    static func clearAll(collections: [String]) {
        for collection in collections {
            UserDefaults.standard.removeObject(forKey: prefix + collection)
        }
    }
}
