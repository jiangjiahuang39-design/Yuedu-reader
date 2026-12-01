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
                    if #available(iOS 18.2, *) {
                        Button {
                            exportTransferableItem(export.item, filename: export.name) {
                                dismiss()
                            }
                        } label: {
                            Label(localized("導出檔案"), systemImage: "square.and.arrow.up")
                        }
                    } else {
                        ShareLink(item: export.item, preview: SharePreview(export.name)) {
                            Label(localized("分享"), systemImage: "square.and.arrow.up")
                        }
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
        if #available(iOS 18.2, *) {
            Button {
                let export = makeExport()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    exportTransferableItem(export.item, filename: export.name)
                }
            } label: {
                Label(label, systemImage: systemImage)
            }
        } else {
            Button {
                onHandoff(makeExport())
            } label: {
                Label(label, systemImage: systemImage)
            }
        }
    }
}

@available(iOS 18.2, *)
@MainActor
private func exportTransferableItem<Item: Transferable>(
    _ item: Item,
    filename: String,
    afterWrite: (() -> Void)? = nil
) {
    if let url = item as? URL {
        afterWrite?()
        NativeDocumentPicker.export(fileURL: url)
        return
    }
    Task { @MainActor in
        do {
            let data = try await item.exported(as: .data)
            let safeName = filename.isEmpty ? "export.dat" : filename
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
            try data.write(to: url, options: .atomic)
            afterWrite?()
            NativeDocumentPicker.export(fileURL: url)
        } catch {
            AppLogger.error("⟐ menu export failed", error: error, context: ["file": filename])
        }
    }
}
