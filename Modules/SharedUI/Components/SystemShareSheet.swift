import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
enum NativeDocumentPicker {
    private static var activeDelegate: NativeDocumentPickerDelegate?

    static func open(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = false,
        onComplete: @escaping (Result<[URL], Error>) -> Void
    ) {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: contentTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = allowsMultipleSelection
        let delegate = NativeDocumentPickerDelegate { urls in
            activeDelegate = nil
            guard !urls.isEmpty else { return }
            onComplete(.success(urls))
        }
        activeDelegate = delegate
        picker.delegate = delegate
        presentWhenReady(picker)
    }

    static func export(fileURL: URL, onComplete: ((Result<URL, Error>) -> Void)? = nil) {
        let picker = UIDocumentPickerViewController(
            forExporting: [fileURL],
            asCopy: true
        )
        let delegate = NativeDocumentPickerDelegate { urls in
            activeDelegate = nil
            if let first = urls.first {
                onComplete?(.success(first))
            }
        }
        activeDelegate = delegate
        picker.delegate = delegate
        presentWhenReady(picker)
    }

    private static func presentWhenReady(_ viewController: UIViewController) {
        Task { @MainActor in
            // Wait if an Alert / Menu / Sheet is currently mid-dismissal so UIKit does not drop present().
            for _ in 0..<20 {
                guard let presenter = topmostViewController() else { return }
                if let presented = presenter.presentedViewController, presented.isBeingDismissed {
                    try? await Task.sleep(for: .milliseconds(80))
                    continue
                }
                if presenter.transitionCoordinator != nil {
                    try? await Task.sleep(for: .milliseconds(80))
                    continue
                }
                presenter.present(viewController, animated: true)
                return
            }
            if let presenter = topmostViewController() {
                presenter.present(viewController, animated: true)
            } else {
                AppLogger.error("⟐ document picker: no presenter available")
            }
        }
    }

    static func topmostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        guard var top = window?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

@MainActor
private final class NativeDocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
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

private struct NativeMultiFileImporterModifier: ViewModifier {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onCompletion: (Result<[URL], Error>) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isPresented) { _, newValue in
            guard newValue else { return }
            isPresented = false
            NativeDocumentPicker.open(
                contentTypes: allowedContentTypes,
                allowsMultipleSelection: allowsMultipleSelection,
                onComplete: onCompletion
            )
        }
    }
}

private struct NativeSingleFileImporterModifier: ViewModifier {
    @Binding var isPresented: Bool
    let allowedContentTypes: [UTType]
    let onCompletion: (Result<URL, Error>) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isPresented) { _, newValue in
            guard newValue else { return }
            isPresented = false
            NativeDocumentPicker.open(
                contentTypes: allowedContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let first = urls.first {
                        onCompletion(.success(first))
                    }
                case .failure(let error):
                    onCompletion(.failure(error))
                }
            }
        }
    }
}

extension View {
    func nativeFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        allowsMultipleSelection: Bool,
        onCompletion: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        modifier(NativeMultiFileImporterModifier(
            isPresented: isPresented,
            allowedContentTypes: allowedContentTypes,
            allowsMultipleSelection: allowsMultipleSelection,
            onCompletion: onCompletion
        ))
    }

    func nativeFileImporter(
        isPresented: Binding<Bool>,
        allowedContentTypes: [UTType],
        onCompletion: @escaping (Result<URL, Error>) -> Void
    ) -> some View {
        modifier(NativeSingleFileImporterModifier(
            isPresented: isPresented,
            allowedContentTypes: allowedContentTypes,
            onCompletion: onCompletion
        ))
    }
}

@MainActor
enum SystemShareSheet {
    static func present(fileURL: URL) {
        NativeDocumentPicker.export(fileURL: fileURL)
    }
}
