import SwiftUI
import UIKit

// «+» у поля ввода: фото, файл, вставка из буфера. Вложения становятся
// временными копиями, а в хранилище попадают только через предложение в чате.
// Сами пикеры (`.documentFilePicker`, `.photosPicker`) и `.alert` живут на
// корневом `ChatView`, а не на `Menu` внутри `safeAreaInset`/`glassEffect`:
// на iOS 26/27 презентация из закрывающегося `Menu` ломала кнопку «Открыть».
struct ChatAttachmentMenu<Content: View>: View {
    let inbox: ChatAttachmentInbox
    let onPickPhotos: () -> Void
    let onPickFiles: () -> Void
    let onAdded: ([ChatAttachment]) -> Void
    let label: () -> Content

    init(
        inbox: ChatAttachmentInbox,
        onPickPhotos: @escaping () -> Void,
        onPickFiles: @escaping () -> Void,
        onAdded: @escaping ([ChatAttachment]) -> Void = { _ in },
        @ViewBuilder label: @escaping () -> Content
    ) {
        self.inbox = inbox
        self.onPickPhotos = onPickPhotos
        self.onPickFiles = onPickFiles
        self.onAdded = onAdded
        self.label = label
    }

    var body: some View {
        Menu {
            Button {
                onPickPhotos()
            } label: {
                Label("Фото", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("chatAttachPhoto")

            Button {
                onPickFiles()
            } label: {
                Label("Файл", systemImage: "doc")
            }
            .accessibilityIdentifier("chatAttachFile")

            // Кнопка, а не PasteButton: в меню PasteButton не встаёт. iOS
            // спросит разрешение на вставку — это её правило
            Button {
                let loading = inbox.beginAdding(providers: UIPasteboard.general.itemProviders)
                Task { onAdded(await loading.value) }
            } label: {
                Label("Вставить", systemImage: "doc.on.clipboard")
            }
            .accessibilityIdentifier("chatAttachPaste")
        } label: {
            label()
        }
        .accessibilityIdentifier("chatAttach")
    }
}

extension ChatAttachmentMenu where Content == ChatAttachmentPlusLabel {
    /// Меню с круглой кнопкой «+», как у поля ввода ChatGPT
    init(
        inbox: ChatAttachmentInbox,
        onPickPhotos: @escaping () -> Void,
        onPickFiles: @escaping () -> Void,
        onAdded: @escaping ([ChatAttachment]) -> Void = { _ in }
    ) {
        self.init(
            inbox: inbox,
            onPickPhotos: onPickPhotos,
            onPickFiles: onPickFiles,
            onAdded: onAdded
        ) { ChatAttachmentPlusLabel() }
    }
}

struct ChatAttachmentPlusLabel: View {
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 36

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: side * 0.47, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: side, height: side)
            .background(Theme.surface, in: Circle())
            .contentShape(Circle())
            .accessibilityLabel("Добавить файл")
    }
}
