import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PendingShareExport<Item: Transferable>: Identifiable {
    let id = UUID()
    let title: String
    let name: String
    let item: Item
}

struct ShareExportSheet<Item: Transferable>: View {
    let export: PendingShareExport<Item>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        exportTransferableToShareSheet(export.item, filename: export.name)
                        dismiss()
                    } label: {
                        Label(localized("分享"), systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text(export.name)
                        .dsSectionFooter()
                }
                .interfaceSectionSurface()
            }
            .softScrollEdges()
            .navigationTitle(export.title)
            .toolbarTitleDisplayMode(.inline)
            .themedAppSurface(for: .settings)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(localized("取消")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

struct MenuShareRow<Item: Transferable>: View {
    let label: String
    var systemImage: String = "square.and.arrow.up"
    let makeExport: () -> PendingShareExport<Item>
    let onHandoff: (PendingShareExport<Item>) -> Void

    var body: some View {
        Button {
            let export = makeExport()
            exportTransferableToShareSheet(export.item, filename: export.name)
        } label: {
            Label(label, systemImage: systemImage)
        }
    }
}

@MainActor
private func exportTransferableToShareSheet<Item: Transferable>(
    _ item: Item,
    filename: String
) {
    if let direct = item as? any DirectFileExportable {
        do {
            let url = try direct.writeTempExportFile()
            SystemShareSheet.present(fileURL: url)
        } catch {
            AppLogger.error("⟐ menu export failed", error: error, context: ["file": filename])
        }
        return
    }
    if let url = item as? URL {
        SystemShareSheet.present(fileURL: url)
        return
    }
    if #available(iOS 18.2, *) {
        Task { @MainActor in
            do {
                let data = try await exportFirstMatchingData(item)
                let safeName = filename.isEmpty ? "export.dat" : filename
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
                try data.write(to: url, options: .atomic)
                SystemShareSheet.present(fileURL: url)
            } catch {
                AppLogger.error("⟐ menu export failed", error: error, context: ["file": filename])
            }
        }
    }
}

@available(iOS 18.2, *)
private func exportFirstMatchingData<Item: Transferable>(_ item: Item) async throws -> Data {
    let candidates: [UTType] = [.json, .plainText, .svg, .data, .item]
    var lastError: Error?
    for type in candidates {
        do {
            return try await item.exported(as: type)
        } catch {
            lastError = error
        }
    }
    throw lastError ?? CocoaError(.fileWriteUnknown)
}
