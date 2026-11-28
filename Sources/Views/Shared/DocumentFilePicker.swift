import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Нативный выбор файлов через `UIDocumentPickerViewController(..., asCopy: true)`.
//
// Почему не SwiftUI `.fileImporter`:
// 1. `.fileImporter` на iOS открывает файлы с `asCopy: false` (in-place). На iOS 26/27
//    при `allowsMultipleSelection: true` и `UTType.item` на файлах из «Загрузок» /
//    iCloud Drive нажатие «Открыть» нередко ничего не делает — удалённый сервис не
//    отдаёт security-scoped ссылку и не закрывает окно.
// 2. `.fileImporter`, навешанный на `Menu` или внутри `safeAreaInset` / `glassEffect`,
//    теряет контекст презентации при закрытии меню.
//
// `asCopy: true` с `[.data, .content]` (любые файлы и документ-пакеты, без папок)
// поручает самой iOS скачать файл из iCloud и выдать локальную копию в песочнице
// до вызова `didPickDocumentsAt`, а презентация идёт напрямую от активного
// `UIViewController` — без двойной обёртки `.sheet` и с корректным сбросом флага
// при свайпе вниз.
enum DocumentFilePicker {
    /// Все обычные файлы (`public.data`, включая файлы без расширения) и
    /// документ-пакеты (`public.content`, например `.pages` / `.rtfd`), но без
    /// голых папок (`public.folder`), чтобы тап по папке открывал её внутри пикера.
    static let defaultContentTypes: [UTType] = [.data, .content]

    @MainActor
    static func makeViewController(
        contentTypes: [UTType] = defaultContentTypes,
        allowsMultipleSelection: Bool = true
    ) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.shouldShowFileExtensions = true
        return picker
    }
}

extension View {
    /// Показывает системный выбор файлов напрямую поверх активного контроллера.
    /// Вешать на корневой контейнер экрана (не на `Menu` и не внутрь `safeAreaInset`).
    func documentFilePicker(
        isPresented: Binding<Bool>,
        contentTypes: [UTType] = DocumentFilePicker.defaultContentTypes,
        allowsMultipleSelection: Bool = true,
        onPick: @escaping ([URL]) -> Void
    ) -> some View {
        background(
            DocumentFilePickerHost(
                isPresented: isPresented,
                contentTypes: contentTypes,
                allowsMultipleSelection: allowsMultipleSelection,
                onPick: onPick
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
    }
}

private struct DocumentFilePickerHost: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        if isPresented {
            context.coordinator.presentIfNeeded(from: host)
        } else {
            context.coordinator.dismissIfNeeded()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var parent: DocumentFilePickerHost
        private weak var presentedPicker: UIDocumentPickerViewController?
        private var deliveredPickerID: ObjectIdentifier?
        private var pendingPresent = false

        init(parent: DocumentFilePickerHost) {
            self.parent = parent
        }

        func presentIfNeeded(from host: UIViewController) {
            guard parent.isPresented, presentedPicker == nil, !pendingPresent else { return }
            guard let presenter = activePresenter(from: host) else {
                // Окно ещё не готово (редко при быстром появлении) — попробуем на следующем тике
                pendingPresent = true
                DispatchQueue.main.async { [weak self, weak host] in
                    guard let self else { return }
                    self.pendingPresent = false
                    guard let host, self.parent.isPresented else { return }
                    self.presentIfNeeded(from: host)
                }
                return
            }

            // Если поверх экрана прямо сейчас закрывается `Menu` или другой sheet —
            // дожидаемся окончания анимации, иначе UIKit молча отклонит презентацию
            if let existing = presenter.presentedViewController {
                if existing.isBeingDismissed {
                    pendingPresent = true
                    let retry: @MainActor () -> Void = { [weak self, weak host] in
                        guard let self else { return }
                        self.pendingPresent = false
                        guard let host, self.parent.isPresented else { return }
                        self.presentIfNeeded(from: host)
                    }
                    if let transition = existing.transitionCoordinator {
                        transition.animate(alongsideTransition: nil) { _ in
                            Task { @MainActor in retry() }
                        }
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            retry()
                        }
                    }
                }
                return
            }

            let picker = DocumentFilePicker.makeViewController(
                contentTypes: parent.contentTypes,
                allowsMultipleSelection: parent.allowsMultipleSelection
            )
            picker.delegate = self
            picker.presentationController?.delegate = self
            presentedPicker = picker

            presenter.present(picker, animated: true) { [weak self, weak picker, weak host] in
                Task { @MainActor in
                    guard let self, let picker else { return }
                    // Если UIKit не смог показать пикер (например, в момент скрытия системного меню),
                    // пробуем один раз повторно, иначе сбрасываем флаг
                    guard picker.presentingViewController == nil else { return }
                    self.presentedPicker = nil
                    if let host, self.parent.isPresented {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak host] in
                            guard let self, let host, self.parent.isPresented, self.presentedPicker == nil else { return }
                            self.presentIfNeeded(from: host)
                        }
                    } else {
                        self.parent.isPresented = false
                    }
                }
            }
        }

        func dismissIfNeeded() {
            pendingPresent = false
            guard let picker = presentedPicker else { return }
            presentedPicker = nil
            if picker.presentingViewController != nil && !picker.isBeingDismissed {
                picker.dismiss(animated: true)
            }
        }

        private func activePresenter(from host: UIViewController) -> UIViewController? {
            guard let root = host.view.window?.rootViewController else { return nil }
            var current = root
            while let next = current.presentedViewController, !next.isBeingDismissed {
                current = next
            }
            return current
        }

        // MARK: - UIDocumentPickerDelegate

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let id = ObjectIdentifier(controller)
            guard deliveredPickerID != id else { return }
            deliveredPickerID = id
            presentedPicker = nil
            pendingPresent = false
            parent.isPresented = false
            if controller.presentingViewController != nil && !controller.isBeingDismissed {
                controller.dismiss(animated: true)
            }
            guard !urls.isEmpty else { return }
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            presentedPicker = nil
            pendingPresent = false
            parent.isPresented = false
        }

        // MARK: - UIAdaptivePresentationControllerDelegate

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            presentedPicker = nil
            pendingPresent = false
            parent.isPresented = false
        }
    }
}
