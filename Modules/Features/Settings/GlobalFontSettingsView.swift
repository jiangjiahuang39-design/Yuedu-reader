import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GlobalFontSettingsView: View {
    @Bindable private var settings = GlobalSettings.shared
    @ObservedObject private var subscription = SubscriptionStore.shared
    @State private var showingImporter = false
    @State private var showsPaywall = false
    @State private var importError: GlobalFontImportError?
    @State private var fontToDelete: UserFontInfo?
    @State private var pickerDelegate: GlobalFontDocumentPickerDelegate?

    var body: some View {
        Form {
            Section {
                selectionButton(
                    title: localized("系統字體"),
                    postScriptName: nil,
                    previewFont: GlobalAppTypography.font(.body, postScriptName: nil)
                )
            } footer: {
                Text(localized("套用於 App 介面，閱讀正文仍使用閱讀設定。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()

            Section(header: Text(localized("已匯入字體")).foregroundStyle(DSColor.textSecondary)) {
                if settings.userFonts.isEmpty {
                    Text(localized("尚未匯入字體"))
                        .font(DSFont.subheadline)
                        .foregroundStyle(DSColor.textSecondary)
                } else {
                    ForEach(settings.userFonts) { font in
                        selectionButton(
                            title: font.displayName,
                            postScriptName: font.postScriptName,
                            previewFont: GlobalAppTypography.font(
                                .body,
                                postScriptName: font.postScriptName
                            )
                        )
                        .swipeActions {
                            Button(role: .destructive) {
                                fontToDelete = font
                            } label: {
                                Label(localized("刪除"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .interfaceSectionSurface()

            Section {
                // Pro: the entry locks, fonts imported earlier stay usable.
                let locked = !ReaderPremiumVisibilityPolicy(isProActive: subscription.isProActive).allowsFontImport
                Button {
                    if locked { showsPaywall = true } else { presentFontPicker() }
                } label: {
                    HStack {
                        Label(localized("匯入字體..."), systemImage: locked ? "lock.fill" : "plus")
                        if locked {
                            Spacer(minLength: DSSpacing.md)
                            Text(localized("需要 Pro"))
                                .foregroundStyle(DSColor.textSecondary)
                        }
                    }
                }
            } footer: {
                Text(localized("匯入後，字體會同時出現在全局字體與閱讀設定。"))
                    .dsSectionFooter()
            }
            .interfaceSectionSurface()
        }
        .softScrollEdges()
        .navigationTitle(localized("全局字體"))
        .toolbarTitleDisplayMode(.inline)
        .themedAppSurface(for: .settings)
        .sheet(isPresented: $showsPaywall) {
            PaywallView(highlightedFeature: .customFonts)
                .environmentObject(subscription)
        }
        .alert(item: $importError) { error in
            Alert(
                title: Text(localized("字體匯入失敗")),
                message: Text(error.message),
                dismissButton: .default(Text(localized("確定")))
            )
        }
        .alert(
            localized("刪除此字體？"),
            isPresented: Binding(
                get: { fontToDelete != nil },
                set: { if !$0 { fontToDelete = nil } }
            ),
            presenting: fontToDelete
        ) { font in
            Button(localized("刪除"), role: .destructive) {
                settings.deleteUserFont(font)
                fontToDelete = nil
            }
            Button(localized("取消"), role: .cancel) {
                fontToDelete = nil
            }
        } message: { font in
            Text(
                font.displayName
                    + "\n"
                    + localized("刪除後，全局字體與閱讀設定將無法再使用此字體。")
            )
        }
    }

    private func selectionButton(
        title: String,
        postScriptName: String?,
        previewFont: Font
    ) -> some View {
        let isSelected = settings.selectedGlobalFontPostScript == postScriptName
        return Button {
            settings.selectedGlobalFontPostScript = postScriptName
        } label: {
            HStack {
                Text(title)
                    .font(previewFont)
                    .foregroundStyle(DSColor.textPrimary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(DSColor.accent)
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static let fontContentTypes: [UTType] = [
        .font,
        UTType(filenameExtension: "ttf") ?? .data,
        UTType(filenameExtension: "otf") ?? .data,
    ]

    private func presentFontPicker() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        guard let presenter = top else { return }

        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: Self.fontContentTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = true
        let delegate = GlobalFontDocumentPickerDelegate { urls in
            pickerDelegate = nil
            guard !urls.isEmpty else { return }
            handleImport(.success(urls))
        }
        pickerDelegate = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            var failures: [String] = []
            for url in urls {
                let shouldStopAccessing = url.startAccessingSecurityScopedResource()
                defer {
                    if shouldStopAccessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    try settings.importGlobalFont(from: url)
                } catch {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !failures.isEmpty {
                importError = GlobalFontImportError(message: failures.joined(separator: "\n"))
            }
        } catch {
            importError = GlobalFontImportError(message: error.localizedDescription)
        }
    }
}

private struct GlobalFontImportError: Identifiable {
    let id = UUID()
    let message: String
}

#Preview {
    NavigationStack {
        GlobalFontSettingsView()
    }
}


@MainActor
private final class GlobalFontDocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private let onComplete: ([URL]) -> Void

    init(onComplete: @escaping ([URL]) -> Void) {
        self.onComplete = onComplete
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        Task { @MainActor in
            onComplete(urls)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            onComplete([])
        }
    }
}
