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
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        exportItem()
                    } label: {
                        Label(localized("導出檔案"), systemImage: "square.and.arrow.up")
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
            .alert(
                localized("導出失敗"),
                isPresented: Binding(
                    get: { exportError != nil },
                    set: { if !$0 { exportError = nil } }
                )
            ) {
                Button(localized("確定"), role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
        }
        .presentationDetents([.medium])
    }

    @MainActor
    private func exportItem() {
        if let direct = export.item as? any DirectFileExportable {
            do {
                let url = try direct.writeTempExportFile()
                NativeDocumentPicker.export(fileURL: url)
            } catch {
                exportError = error.localizedDescription
            }
            return
        }
        if let url = export.item as? URL {
            NativeDocumentPicker.export(fileURL: url)
            return
        }
        if #available(iOS 18.2, *) {
            Task { @MainActor in
                do {
                    let data = try await exportFirstMatchingData(export.item)
                    let safeName = export.name.isEmpty ? "export.dat" : export.name
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
                    try data.write(to: url, options: .atomic)
                    NativeDocumentPicker.export(fileURL: url)
                } catch {
                    exportError = error.localizedDescription
                }
            }
        } else {
            exportError = localized("當前系統版本不支援此導出方式")
        }
    }
}

struct MenuShareRow<Item: Transferable>: View {
    let label: String
    var systemImage: String = "square.and.arrow.up"
    let makeExport: () -> PendingShareExport<Item>
    let onHandoff: (PendingShareExport<Item>) -> Void

    var body: some View {
        Button {
            onHandoff(makeExport())
        } label: {
            Label(label, systemImage: systemImage)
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
