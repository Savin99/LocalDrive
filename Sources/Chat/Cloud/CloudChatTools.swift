import Foundation

/// Побочные эффекты вызова инструмента в ходе агента: карточки, интерактивный
/// GenUI-виджет (`render_ui`), предложение запомнить владельца и открытые документы.
struct CloudChatToolEffects {
    var cards: [ChatCard] = []
    var genUI: GenUIDocument?
    var ownerSuggestion: OwnerSuggestion?
    var citedDocumentIDs: [Int64] = []
}

// Инструменты облачного чата на iPhone. Модели видны только папки, доступные
// для поиска. Серия, номер документа и код подразделения уходят только маской
// «•••• ••••85»; из выдержек текста вырезаются строки MRZ и сами номера.
// Изменения файлов, полей и карточек модель только предлагает — решает человек
@MainActor
final class CloudChatTools {
    private let search: SearchService
    private let proposals: FileProposalMaker?
    /// Вложения текущего чата: для инструмента view_attachment
    var inbox: ChatAttachmentInbox?
    /// «Карточки»: найти, показать, предложить новую (CloudChatFactTools)
    var facts: FactStore?
    /// Номера и коды документов, которые проходили через инструменты: в
    /// ответе модели они закрываются маской, даже если она их угадала
    private var sensitive: Set<String> = []

    init(search: SearchService, proposals: FileProposalMaker?, inbox: ChatAttachmentInbox? = nil) {
        self.search = search
        self.proposals = proposals
        self.inbox = inbox
    }

    func forgetSensitive() {
        sensitive = []
    }

    func run(_ name: String, arguments: CloudJSON, cards: inout [ChatCard]) async -> CloudJSON {
        var effects = CloudChatToolEffects(cards: cards)
        let result = await run(name, arguments: arguments, effects: &effects)
        cards = effects.cards
        return result
    }

    func run(_ name: String, arguments: CloudJSON, effects: inout CloudChatToolEffects) async -> CloudJSON {
        if CloudChatFactTools.names.contains(name) {
            return CloudChatFactTools.run(name, arguments: arguments, facts: facts, cards: &effects.cards)
        }
        switch name {
        case "search_documents": return await searchDocuments(arguments)
        case "list_documents": return await listDocuments(arguments)
        case "list_folders": return listFolders(arguments)
        case "list_files": return listFiles(arguments)
        case "get_document": return await getDocument(arguments, cited: &effects.citedDocumentIDs)
        case "list_expiring": return await listExpiring(arguments)
        case "view_document": return await viewDocument(arguments, cited: &effects.citedDocumentIDs)
        case "view_attachment": return await viewAttachment(arguments)
        case "show_cards": return await showCards(arguments, cards: &effects.cards)
        case "propose_file_actions": return await proposeFileActions(arguments, cards: &effects.cards)
        case "propose_field_fix": return await proposeFieldFix(arguments, cards: &effects.cards)
        case "propose_set_owner": return await proposeSetOwner(arguments, suggestion: &effects.ownerSuggestion)
        case "load_ui_skill": return loadUISkill(arguments)
        case "render_ui": return renderUI(arguments, genUI: &effects.genUI)
        default: return ["error": .string("Нет такого инструмента: \(name)")]
        }
    }

    // MARK: - Чтение

    private func searchDocuments(_ arguments: CloudJSON) async -> CloudJSON {
        let query = arguments["query"]?.string ?? ""
        let types = Set((arguments["types"]?.array ?? []).compactMap { $0.string.flatMap(DocumentType.init(rawValue:)) })
        let rawOwner = arguments["owner"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let owner = rawOwner.isEmpty ? [] : SearchText.tokens(in: rawOwner).map(\.word)
        // Слово запроса и его синонимы: «регистрация» найдёт «место жительства»
        var results: [SearchResult] = []
        var seen = Set<Int64>()
        for variant in CloudChatSynonyms.variants(of: query) {
            for result in await search.search(variant, limit: 25) {
                guard let id = result.documentID, seen.insert(id).inserted else { continue }
                results.append(result)
            }
        }
        let ids = results.compactMap(\.documentID)
        let fields = await search.fields(for: ids)
        let metadata = await search.metadata(for: ids)
        var documents: [CloudJSON] = []
        // Владелец сужает поиск; если по владельцу совпадений нет, возвращаем
        // результаты без фильтра владельца, но ЧЕСТНО помечаем `relaxed_filters`
        let owned = owner.isEmpty ? [] : results.filter { result in
            result.documentID.map { id in ChatRouter.nameMatches(owner, owner: fields[id]?.first { $0.key == FieldKey.fullName }?.value ?? "") } ?? false
        }
        let relaxedOwner = !owner.isEmpty && owned.isEmpty && !results.isEmpty
        let filterByOwner = !owned.isEmpty
        for result in results {
            guard let id = result.documentID else { continue }
            if !types.isEmpty, !types.contains(result.type) { continue }
            let name = fields[id]?.first { $0.key == FieldKey.fullName }?.value ?? ""
            if filterByOwner, !ChatRouter.nameMatches(owner, owner: name) { continue }
            remember(fields[id] ?? [])
            var item = summary(id: id, title: result.file.name, type: result.type, folder: result.folder, owner: name)
            if let page = result.page { item["page"] = .number(Double(page)) }
            if let snippet = result.snippet { item["snippet"] = .string(clean(String(snippet.characters), fields: fields[id] ?? [])) }
            if let meta = metadata[id] { item["meta"] = describe(meta) }
            documents.append(.object(item))
        }
        if documents.isEmpty {
            return [
                "documents": [],
                "total": 0,
                "shown": 0,
                "note": "По распознанному тексту и полям совпадений нет. Штампы, подписи и рукописные отметки не всегда распознаются в тексте — при необходимости их можно проверить на скане через view_document.",
            ]
        }
        var response: [String: CloudJSON] = [
            "documents": .array(documents),
            "total": .number(Double(documents.count)),
            "shown": .number(Double(documents.count)),
        ]
        if relaxedOwner {
            response["relaxed_filters"] = ["owner"]
            response["note"] = .string("По владельцу «\(rawOwner)» точных совпадений не было (у части документов поле владельца не заполнено); показаны совпадения без фильтра владельца — проверь принадлежность.")
        }
        return .object(response)
    }

    /// Страницы документа картинками: модель смотрит скан сама.
    /// Если передан id вложения чата (`a1`…), прозрачно открывает вложение.
    private func viewDocument(_ arguments: CloudJSON, cited: inout [Int64]) async -> CloudJSON {
        if let raw = arguments["id"]?.string, raw.hasPrefix("a"), inbox != nil {
            return await viewAttachment(arguments)
        }
        guard let raw = arguments["id"]?.string, let id = ChatCard.decodeID(raw),
              let document = await search.documents(ids: [id]).first,
              let folder = search.searchableFolders.first(where: { $0.id == document.folderID }),
              let url = search.fileURL(for: document) else {
            return ["error": "Документ не найден"]
        }
        if !cited.contains(id) { cited.append(id) }
        let fields = await search.fields(for: [id])[id] ?? []
        remember(fields)
        let pages = arguments["pages"]?.array?.compactMap(\.int)
        let owner = fields.first { $0.key == FieldKey.fullName }?.value ?? ""
        var result = summary(id: id, title: document.fileName, type: document.type, folder: folder, owner: owner)
        if let spreads = await spreads(of: document, owner: owner) { result["other_pages"] = spreads }
        let loaded = await Task.detached(priority: .userInitiated) { CloudChatPages.load(url, pages: pages) }.value
        guard let loaded, !loaded.images.isEmpty else {
            // Текстовый файл — отдаём текст с честным флагом обрезки и подсказкой пагинации
            if let text = await search.documentText(id: id) {
                let cleaned = clean(text, fields: fields)
                let clipped = String(cleaned.prefix(4000))
                result["text"] = .string(clipped)
                result["total_chars"] = .number(Double(cleaned.count))
                result["text_truncated"] = .bool(cleaned.count > clipped.count)
                if cleaned.count > clipped.count {
                    result["next_char_offset"] = .number(Double(clipped.count))
                }
            }
            result["note"] = "У файла нет страниц-картинок — выше его текст. Для дочитывания длинного текста используй get_document с char_offset."
            return .object(result)
        }
        let shownNumbers = loaded.images.map(\.number)
        let omitted = loaded.total > shownNumbers.count
            ? (1...loaded.total).filter { !shownNumbers.contains($0) }
            : []
        result["pages_total"] = .number(Double(loaded.total))
        result["pages_shown"] = .array(shownNumbers.map { .number(Double($0)) })
        if !omitted.isEmpty {
            result["omitted_pages"] = .array(omitted.prefix(20).map { .number(Double($0)) })
        }
        result["note"] = "Страницы — картинками ниже. Серию, номер документа и код подразделения в тексте ответа не пиши."
        result["_images"] = .array(loaded.images.map { .string($0.jpeg.base64EncodedString()) })
        result["_image_labels"] = .array(loaded.images.map { .string("[Документ \(ChatCard.encodeID(id)) · стр. \($0.number)/\(loaded.total)]") })
        return .object(result)
    }

    /// Страницы и текст вложения текущего чата (`a1`, `a2`…): модель может
    /// пересмотреть присланный файл или полистать следующие страницы PDF / текст.
    private func viewAttachment(_ arguments: CloudJSON) async -> CloudJSON {
        guard let inbox else { return ["error": "Вложения чата недоступны"] }
        guard let id = arguments["id"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return ["error": "Укажи id вложения, например a1"]
        }
        guard let item = inbox.item(id) else {
            if let folder = inbox.savedFolders[id] {
                let name = inbox.names[id] ?? id
                return ["error": .string("Вложение «\(name)» уже сохранено в папку «\(folder)» — найди его среди документов хранилища.")]
            }
            let available = inbox.items.map { "\($0.id) («\($0.name)»)" }.joined(separator: ", ")
            return ["error": .string(available.isEmpty ? "Вложение \(id) не найдено." : "Вложение \(id) не найдено. Доступные вложения чата: \(available).")]
        }
        let pages = arguments["pages"]?.array?.compactMap(\.int)
        let charOffset = max(0, arguments["char_offset"]?.int ?? 0)
        var result: [String: CloudJSON] = [
            "id": .string(item.id),
            "name": .string(item.name),
        ]
        guard let loaded = await inbox.modelPages(id, pages: pages, textOffset: charOffset) else {
            result["note"] = "Этот формат файла нельзя показать картинкой или прочитать как текст."
            return .object(result)
        }
        result["pages_total"] = .number(Double(loaded.totalPages))
        if let text = loaded.text, !text.isEmpty {
            result["text"] = .string(text)
            result["total_chars"] = .number(Double(loaded.totalTextChars))
            result["text_truncated"] = .bool(loaded.textTruncated)
            if loaded.textTruncated {
                result["next_char_offset"] = .number(Double(loaded.textOffset + text.count))
            }
        }
        if !loaded.images.isEmpty {
            let shownNumbers = loaded.images.map(\.number)
            let omitted = loaded.totalPages > shownNumbers.count
                ? (1...loaded.totalPages).filter { !shownNumbers.contains($0) }
                : []
            result["pages_shown"] = .array(shownNumbers.map { .number(Double($0)) })
            if !omitted.isEmpty {
                result["omitted_pages"] = .array(omitted.prefix(20).map { .number(Double($0)) })
            }
            result["note"] = "Страницы вложения — картинками ниже."
            result["_images"] = .array(loaded.images.map { .string($0.jpeg.base64EncodedString()) })
            result["_image_labels"] = .array(loaded.images.map { .string("[Вложение \(item.id) («\(item.name)») · стр. \($0.number)/\(loaded.totalPages)]") })
        } else if loaded.rawFile != nil {
            result["note"] = "Офисный файл передан в контексте исходного сообщения."
        }
        return .object(result)
    }

    private func listDocuments(_ arguments: CloudJSON) async -> CloudJSON {
        let type = arguments["type"]?.string.flatMap(DocumentType.init(rawValue:))
        let folderID = arguments["folder_id"]?.string.flatMap(UUID.init(uuidString:))
        let offset = max(0, arguments["offset"]?.int ?? 0)
        let limit = 40
        let folders = Dictionary(uniqueKeysWithValues: search.searchableFolders.map { ($0.id, $0) })
        let all = await search.documents(ofTypes: type.map { [$0] } ?? DocumentType.allCases)
            .filter { folderID == nil || $0.folderID == folderID }
            .sorted { $0.id > $1.id }
        let slice = offset < all.count ? Array(all.dropFirst(offset).prefix(limit)) : []
        let fields = await search.fields(for: slice.map(\.id))
        let documents: [CloudJSON] = slice.compactMap { document in
            guard let folder = folders[document.folderID] else { return nil }
            remember(fields[document.id] ?? [])
            let owner = fields[document.id]?.first { $0.key == FieldKey.fullName }?.value ?? ""
            return .object(summary(id: document.id, title: document.fileName, type: document.type, folder: folder, owner: owner))
        }
        let hasMore = offset + documents.count < all.count
        var response: [String: CloudJSON] = [
            "documents": .array(documents),
            "total": .number(Double(all.count)),
            "shown": .number(Double(documents.count)),
            "has_more": .bool(hasMore),
        ]
        if hasMore { response["next_offset"] = .number(Double(offset + documents.count)) }
        return .object(response)
    }

    /// Папки с деревом: `parent_id` — внутри какой лежит, `path` — путь от
    /// верхнего уровня. Родитель папки, доступной для поиска, тоже доступен
    private func listFolders(_ arguments: CloudJSON) -> CloudJSON {
        let all = search.searchableFolders
        let folders: [CloudJSON] = all.map { folder in
            [
                "id": .string(folder.id.uuidString),
                "name": .string(folder.name),
                "parent_id": folder.parentID.map { CloudJSON.string($0.uuidString) } ?? CloudJSON.null,
                "path": .string(search.path(of: folder)),
                "files": .number(Double(search.files(in: folder).count)),
            ]
        }
        return [
            "folders": .array(folders),
            "total": .number(Double(all.count)),
            "shown": .number(Double(folders.count)),
            "has_more": false,
        ]
    }

    private func listFiles(_ arguments: CloudJSON) -> CloudJSON {
        guard let id = arguments["folder_id"]?.string.flatMap(UUID.init(uuidString:)),
              let folder = search.searchableFolders.first(where: { $0.id == id }) else {
            return ["error": "Нет такой папки"]
        }
        let offset = max(0, arguments["offset"]?.int ?? 0)
        let limit = 60
        let all = search.files(in: folder)
        let slice = offset < all.count ? Array(all.dropFirst(offset).prefix(limit)) : []
        let files: [CloudJSON] = slice.map { file in
            ["name": .string(file.name), "size": .number(Double(file.size)),
             "added": .string(ISO8601DateFormatter().string(from: file.addedAt))]
        }
        let hasMore = offset + files.count < all.count
        var response: [String: CloudJSON] = [
            "folder": .string(search.path(of: folder)),
            "files": .array(files),
            "total": .number(Double(all.count)),
            "shown": .number(Double(files.count)),
            "has_more": .bool(hasMore),
        ]
        if hasMore { response["next_offset"] = .number(Double(offset + files.count)) }
        return .object(response)
    }

    private func getDocument(_ arguments: CloudJSON, cited: inout [Int64]) async -> CloudJSON {
        guard let raw = arguments["id"]?.string, let id = ChatCard.decodeID(raw),
              let document = await search.documents(ids: [id]).first,
              let folder = search.searchableFolders.first(where: { $0.id == document.folderID }) else {
            return ["error": "Документ не найден"]
        }
        if !cited.contains(id) { cited.append(id) }
        let fields = await search.fields(for: [id])[id] ?? []
        remember(fields)
        var values: [String: CloudJSON] = [:]
        var fieldMeta: [String: CloudJSON] = [:]
        for field in fields {
            let masked = FieldKey.isSensitive(field.key) ? FieldMask.masked(field.value) : field.value
            values[field.key] = .string(masked)
            fieldMeta[field.key] = [
                "confidence": .number((field.confidence * 100).rounded() / 100),
                "source": .string(field.source.rawValue),
                "verified": .bool(field.verified),
            ]
        }
        let owner = fields.first { $0.key == FieldKey.fullName }?.value ?? ""
        var result = summary(id: id, title: document.fileName, type: document.type, folder: folder, owner: owner)
        result["pages_total"] = .number(Double(max(1, document.pageCount)))
        result["fields"] = .object(values)
        if !fieldMeta.isEmpty { result["field_meta"] = .object(fieldMeta) }
        if let spreads = await spreads(of: document, owner: owner) { result["other_pages"] = spreads }
        if let meta = await search.metadata(for: [id])[id] {
            result["meta"] = describe(meta)
        }
        let pageFrom = arguments["page_from"]?.int
        let pageTo = arguments["page_to"]?.int
        let charOffset = max(0, arguments["char_offset"]?.int ?? 0)
        let maxChars = min(12_000, max(400, arguments["max_chars"]?.int ?? 4000))

        let pages = await search.documentPages(id: id)
        let fullText: String?
        if !pages.isEmpty {
            let filtered = pages.filter { entry in
                if let pageFrom, entry.page < pageFrom { return false }
                if let pageTo, entry.page > pageTo { return false }
                return true
            }
            if !filtered.isEmpty {
                result["pages_returned"] = .array(filtered.map { .number(Double($0.page)) })
                fullText = filtered.count > 1 || document.pageCount > 1
                    ? filtered.map { "[Стр. \($0.page)]\n\($0.text)" }.joined(separator: "\n\n")
                    : filtered[0].text
            } else {
                fullText = nil
            }
        } else {
            fullText = await search.documentText(id: id)
        }

        if let fullText {
            let cleaned = clean(fullText, fields: fields)
            let totalChars = cleaned.count
            result["total_chars"] = .number(Double(totalChars))
            if charOffset < totalChars {
                let start = cleaned.index(cleaned.startIndex, offsetBy: charOffset)
                let slice = String(cleaned[start...].prefix(maxChars))
                let truncated = charOffset + slice.count < totalChars
                result["text"] = .string(slice)
                result["text_truncated"] = .bool(truncated)
                if truncated { result["next_char_offset"] = .number(Double(charOffset + slice.count)) }
            } else {
                result["text"] = ""
                result["text_truncated"] = false
            }
        }
        return .object(result)
    }

    /// Что скоро истекает: срок из метаданных (valid_until) и сроки паспортов
    private func listExpiring(_ arguments: CloudJSON) async -> CloudJSON {
        let horizon = arguments["before"]?.string.flatMap(DocumentReadingMerge.date)
            ?? Calendar(identifier: .gregorian).date(byAdding: .year, value: 1, to: Date())
            ?? Date()
        let offset = max(0, arguments["offset"]?.int ?? 0)
        let limit = 30
        let folders = Dictionary(uniqueKeysWithValues: search.searchableFolders.map { ($0.id, $0) })
        let stored = await search.documents(ofTypes: DocumentType.allCases)
        let ids = stored.map(\.id)
        let fields = await search.fields(for: ids)
        let metadata = await search.metadata(for: ids)
        var expiring: [(Date, CloudJSON)] = []
        for document in stored {
            guard let folder = folders[document.folderID] else { continue }
            let values = Dictionary((fields[document.id] ?? []).map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
            let until = metadata[document.id]?.validUntil.nilIfEmpty
            guard let date = DocumentValidity.of(type: document.type, fields: values, validUntil: until).date, date <= horizon else { continue }
            remember(fields[document.id] ?? [])
            var entry = summary(id: document.id, title: metadata[document.id]?.title.nilIfEmpty ?? document.fileName,
                                type: document.type, folder: folder, owner: values[FieldKey.fullName] ?? "")
            entry["valid_until"] = .string(DocumentAnalyzer.format(Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)))
            expiring.append((date, .object(entry)))
        }
        let sorted = expiring.sorted { $0.0 < $1.0 }
        let slice = offset < sorted.count ? Array(sorted.dropFirst(offset).prefix(limit).map(\.1)) : []
        let hasMore = offset + slice.count < sorted.count
        var response: [String: CloudJSON] = [
            "documents": .array(slice),
            "total": .number(Double(sorted.count)),
            "shown": .number(Double(slice.count)),
            "has_more": .bool(hasMore),
        ]
        if hasMore { response["next_offset"] = .number(Double(offset + slice.count)) }
        return .object(response)
    }

    /// Соседние документы того же вида в той же папке (кандидаты на другие развороты,
    /// например прописка у паспорта РФ). Поле `same_owner` помогает не перепутать
    /// паспорта разных людей в одной семейной папке.
    private func spreads(of document: StoredDocument, owner: String) async -> CloudJSON? {
        let others = await search.documents(ofTypes: [document.type])
            .filter { $0.folderID == document.folderID && $0.id != document.id }
            .prefix(8)
        guard !others.isEmpty else { return nil }
        let otherFields = await search.fields(for: others.map(\.id))
        let ownerKey = owner.isEmpty ? nil : ChatRouter.personKey(owner)
        return .array(others.map { other in
            let otherOwner = otherFields[other.id]?.first { $0.key == FieldKey.fullName }?.value ?? ""
            var item: [String: CloudJSON] = [
                "id": .string(ChatCard.encodeID(other.id)),
                "title": .string(other.fileName),
                "candidate": true,
            ]
            if !otherOwner.isEmpty { item["owner"] = .string(otherOwner) }
            if let ownerKey {
                item["same_owner"] = .bool(otherOwner.isEmpty || ChatRouter.personKey(otherOwner) == ownerKey)
            }
            return .object(item)
        })
    }

    /// Метаданные для модели: номера договоров и полисов — маской, их цифры
    /// закрываются и в ответе
    private func describe(_ meta: DocumentMetadata) -> CloudJSON {
        for identifier in meta.identifiers {
            let digits = identifier.value.filter(\.isNumber)
            if digits.count >= 4 { sensitive.insert(digits) }
        }
        var object: [String: CloudJSON] = [
            "title": .string(meta.title), "summary": .string(meta.summary), "kind": .string(meta.kind),
            "category": .string(meta.category), "tags": .array(meta.tags.map { .string($0) }),
            "people": .array(meta.people.map { ["name": .string($0.name), "role": .string($0.role)] }),
            "organizations": .array(meta.organizations.map { .string($0) }),
            "identifiers": .array(meta.identifiers.map { ["label": .string($0.label), "value": .string(FieldMask.masked($0.value))] }),
            "amounts": .array(meta.amounts.map { ["label": .string($0.label), "value": .string($0.value), "currency": .string($0.currency)] }),
        ]
        if !meta.documentDate.isEmpty { object["document_date"] = .string(meta.documentDate) }
        if !meta.validUntil.isEmpty { object["valid_until"] = .string(meta.validUntil) }
        return .object(object)
    }

    private func summary(id: Int64, title: String, type: DocumentType, folder: VaultFolder, owner: String) -> [String: CloudJSON] {
        var summary: [String: CloudJSON] = [
            "id": .string(ChatCard.encodeID(id)),
            "title": .string(title),
            "type": .string(type.rawValue),
            "folder_id": .string(folder.id.uuidString),
            "folder": .string(search.path(of: folder)),
        ]
        if !owner.isEmpty { summary["owner"] = .string(owner) }
        return summary
    }

    /// Выдержка для модели: без строк MRZ и без номеров документа. Выдержка
    /// поиска — одна строка, где MRZ идёт вперемешку с текстом: построчный
    /// фильтр её пропускал, и номер паспорта уходил модели целиком (нашёл тест
    /// агента 24.10.2026). Поэтому MRZ вырезается и по словам
    private func clean(_ text: String, fields: [DocumentField]) -> String {
        let lines = text.components(separatedBy: .newlines)
            .filter { !MRZNameReader.looksLikeMRZ($0) }
            .map { line in line.split(separator: " ", omittingEmptySubsequences: false).filter { !Self.looksLikeMRZFragment($0) }.joined(separator: " ") }
        let numbers = Set(fields.filter { FieldKey.isSensitive($0.key) }.map { $0.value.filter(\.isNumber) }.filter { $0.count >= 4 })
        return CloudChatMask.apply(lines.joined(separator: "\n"), sensitive: numbers)
    }

    /// Кусок машиночитаемой строки: заполнитель «<» или длинное слово из
    /// латиницы и цифр, где цифр не меньше шести
    static func looksLikeMRZFragment(_ word: Substring) -> Bool {
        if word.contains("<") { return true }
        guard word.count >= 10 else { return false }
        let mrz = word.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        return mrz && word.filter(\.isNumber).count >= 6
    }

    private func remember(_ fields: [DocumentField]) {
        for field in fields where field.key == FieldKey.seriesNumber || field.key == FieldKey.departmentCode {
            let digits = field.value.filter(\.isNumber)
            if digits.count >= 4 { sensitive.insert(digits) }
        }
    }

    func mask(_ text: String) -> String {
        CloudChatMask.apply(text, sensitive: sensitive)
    }

    // MARK: - Карточки и предложения

    /// Карточки из каталога — в том же JSON, что у чата на правилах. Документ
    /// вне разрешённых папок отпадёт при подстановке значений
    private func showCards(_ arguments: CloudJSON, cards: inout [ChatCard]) async -> CloudJSON {
        var shown = 0
        for raw in arguments["cards"]?.array ?? [] {
            guard let card = try? JSONDecoder().decode(ChatCard.self, from: raw.data) else { continue }
            let visible = await search.documents(ids: card.documentIDs)
            guard card.documentIDs.allSatisfy({ id in visible.contains { $0.id == id } }) else { continue }
            cards.append(card)
            shown += 1
        }
        return ["shown": .number(Double(shown))]
    }

    /// Файл можно назвать id документа из описи: {"document_id": "d32"} вместо
    /// папки и точного имени. Модель видит в описи название документа, а не
    /// имя файла, и на стенде агента переносила «Договор аренды квартиры»,
    /// которого как файла нет (24.10.2026)
    private func resolvingDocuments(_ arguments: CloudJSON) async -> CloudJSON {
        func resolve(_ file: CloudJSON) async -> CloudJSON {
            guard let raw = file["document_id"]?.string, let id = ChatCard.decodeID(raw),
                  let document = await search.documents(ids: [id]).first else { return file }
            return ["folder_id": .string(document.folderID.uuidString), "name": .string(document.fileName)]
        }
        guard var object = arguments.object, let actions = arguments["actions"]?.array else { return arguments }
        var resolved: [CloudJSON] = []
        for action in actions {
            guard var fields = action.object else { resolved.append(action); continue }
            if let files = fields["files"]?.array {
                var list: [CloudJSON] = []
                for file in files { list.append(await resolve(file)) }
                fields["files"] = .array(list)
            }
            if let file = fields["file"] { fields["file"] = await resolve(file) }
            resolved.append(.object(fields))
        }
        object["actions"] = .array(resolved)
        return .object(object)
    }

    /// Поправка поля, распознанного с ошибкой: карточка «было → станет».
    /// Поле меняется только по кнопке человека
    private func proposeFieldFix(_ arguments: CloudJSON, cards: inout [ChatCard]) async -> CloudJSON {
        guard let raw = arguments["document_id"]?.string, let id = ChatCard.decodeID(raw),
              await !search.documents(ids: [id]).isEmpty else { return ["error": "Документ не найден"] }
        guard let key = arguments["key"]?.string, FieldKey.order.contains(key) else { return ["error": "Нет такого поля"] }
        // «?», «…» вместо значения — модель его не знает: пусть спросит.
        // Живая проверка 25.10.2026: карточка «станет: ?»
        guard let value = arguments["value"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.contains(where: { $0.isLetter || $0.isNumber }) else {
            return ["error": "Правильное значение неизвестно — спроси человека, как правильно, и не показывай карточку"]
        }
        var normalized = ChatFieldFix.isDate(key) ? (ChatFieldFix.normalizedDate(value) ?? value) : value
        // «Трошкина О. П.», «Ольга Трошкина», «Трошкина» — правка ложится на
        // текущее ФИО: одно новое слово заменяет самое похожее; ни на что не
        // похожее одно слово — фамилия
        if key == FieldKey.fullName,
           let current = await search.fields(for: [id])[id]?.first(where: { $0.key == key })?.value {
            let corrected = ChatFieldFix.correctedName(normalized, current: current)
            if corrected.contains(" ") {
                normalized = corrected
            } else {
                let fix = ChatFieldFix(key: key, namePart: .surname, answer: normalized)
                normalized = fix.resolvedValue(current: current) ?? normalized
            }
        }
        cards.append(.fieldFix(documentID: id, key: key, value: normalized))
        return ["shown": true, "note": "Карточка исправления показана пользователю. Изменение применится, только когда он нажмёт «Принять»."]
    }

    private func proposeFileActions(_ arguments: CloudJSON, cards: inout [ChatCard]) async -> CloudJSON {
        guard let proposals else { return ["error": "Действия с файлами пока недоступны в этой сборке"] }
        do {
            cards.append(try proposals(await resolvingDocuments(arguments).data))
            return ["proposed": true, "note": "Карточка предложения показана пользователю. Ничего не изменится, пока он не нажмёт «Принять». Если есть вопрос по сути или нужно что-то пояснить — напиши ответ пользователю."]
        } catch {
            return ["error": .string("Предложение не собралось: \(error.localizedDescription)")]
        }
    }

    /// Предложить запомнить владельца хранилища: под ответом появится кнопка «Запомнить: это я — …».
    private func proposeSetOwner(_ arguments: CloudJSON, suggestion: inout OwnerSuggestion?) async -> CloudJSON {
        let raw = arguments["full_name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return ["error": "Укажи ФИО или имя владельца"] }
        let words = SearchText.tokens(in: raw).map(\.word)
        let people = await search.peopleNames()
        let matched = words.isEmpty ? [] : people.filter { ChatRouter.nameMatches(words, owner: $0) }
        let resolved = matched.count == 1 ? matched[0] : raw
        let short = ChatRouter.shortName(resolved)
        if search.owner.owns(fullName: resolved) {
            return ["already_owner": true, "name": .string(short)]
        }
        suggestion = OwnerSuggestion(fullName: resolved, name: short)
        return [
            "proposed": true,
            "name": .string(short),
            "note": .string("Кнопка «Запомнить: это я — \(short)» будет показана под ответом; владелец сохранится после нажатия пользователем."),
        ]
    }

    /// Progressive Disclosure уровень 2: спецификация и примеры нативного GenUI DSL.
    private func loadUISkill(_ arguments: CloudJSON) -> CloudJSON {
        let topics = arguments["topics"]?.array?.compactMap(\.string) ?? []
        return CloudChatGenUI.skillDoc(topics: topics)
    }

    /// Progressive Disclosure уровень 3: валидация и отрисовка нативного GenUI-виджета.
    private func renderUI(_ arguments: CloudJSON, genUI: inout GenUIDocument?) -> CloudJSON {
        let parsed: JSONValue
        if let raw = arguments["spec_json"]?.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let json = try? JSONValue(parsing: raw) else {
                return ["ok": false, "issues": ["spec_json не является валидным JSON. Проверь кавычки и скобки и вызови render_ui снова."]]
            }
            parsed = json
        } else {
            return ["ok": false, "issues": ["Передай JSON-спецификацию виджета в параметре spec_json."]]
        }
        let masked = GenUIStreamFeed.masked(parsed, with: { self.mask($0) })
        let validation = GenUIValidator.document(from: masked)
        let document = validation.document
        let hasContent = !document.blocks.isEmpty || !document.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasContent else {
            let messages = validation.issues.isEmpty
                ? ["В спецификации нет ни одного валидного блока. Подгрузи load_ui_skill и проверь поля блоков."]
                : validation.issues.map(\.description)
            return ["ok": false, "issues": .array(messages.map { .string($0) })]
        }
        genUI = document
        var response: [String: CloudJSON] = [
            "ok": true,
            "blocks": .number(Double(document.blocks.count)),
            "note": "Интерактивный виджет показан пользователю. Не дублируй его содержимое длинным текстом — при желании добавь короткий вывод.",
        ]
        if !validation.issues.isEmpty {
            response["warnings"] = .array(validation.issues.map { .string($0.description) })
        }
        return .object(response)
    }
}

/// Синонимы понятий документов: штампы пишут по-разному. Запрос ищется и
/// словами каждой группы, где есть его слово
enum CloudChatSynonyms {
    static let groups: [[String]] = [
        ["регистрация", "прописка", "зарегистрирован", "место жительства", "адрес"],
        ["брак", "заключение брака", "семейное положение", "супруг", "супруга"],
        ["дети", "ребёнок", "сведения о детях", "сын", "дочь"],
        ["воинская обязанность", "военный билет", "воинский учёт"],
        ["ранее выданный паспорт", "ранее выданные паспорта"],
        ["группа крови", "резус"],
    ]

    /// Запрос и его варианты по синонимам — без повторов
    static func variants(of query: String) -> [String] {
        let stems = Set(SearchText.tokens(in: query).map(\.stem))
        var result = [query]
        for group in groups where group.contains(where: { term in SearchText.tokens(in: term).contains { stems.contains($0.stem) } }) {
            for term in group where !result.contains(term) { result.append(term) }
        }
        return result
    }
}

/// Номера документов в тексте модели закрываются маской: в ответе их быть не
/// должно, номера показывают карточки. Цифры номера могут идти с пробелами и
/// дефисами — «45 09 123456», «770-120»
enum CloudChatMask {
    static func apply(_ text: String, sensitive: Set<String>) -> String {
        guard !sensitive.isEmpty else { return text }
        var result = text
        for digits in sensitive.sorted(by: { $0.count > $1.count }) {
            let pattern = digits.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[\s\-–—]?"#)
            guard let regex = try? NSRegularExpression(pattern: "(?<!\\d)\(pattern)(?!\\d)") else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "••••")
        }
        return result
    }
}

// MARK: - Инструкция и инструменты

/// Единый конвертер строгой схемы OpenAI (Function calling / Structured Outputs strict mode):
/// у каждого объекта `additionalProperties: false` и все ключи в `required`;
/// необязательные `enum`, `array`, `object` и `$ref` оборачиваются в `anyOf: [schema, {"type": "null"}]`
/// (как в `GenUIJSONSchema.swift`, иначе `enum` без `null` запрещает передавать `null`, а union-массивы
/// могут отклоняться строгим режимом); простые скаляры получают `type: [T, "null"]`.
enum CloudSchema {
    static func strict(_ schema: CloudJSON) -> CloudJSON {
        guard case .object(var object) = schema else { return schema }
        if let properties = object["properties"]?.object {
            let required = Set(object["required"]?.array?.compactMap(\.string) ?? [])
            object["properties"] = .object(properties.mapValues(strict).reduce(into: [:]) { result, entry in
                result[entry.key] = required.contains(entry.key) ? entry.value : nullable(entry.value)
            })
            object["required"] = .array(properties.keys.sorted().map { .string($0) })
            object["additionalProperties"] = false
        }
        if let items = object["items"] { object["items"] = strict(items) }
        for combinator in ["anyOf", "oneOf", "allOf"] {
            if let branches = object[combinator]?.array {
                object[combinator] = .array(branches.map(strict))
            }
        }
        return .object(object)
    }

    private static func nullable(_ schema: CloudJSON) -> CloudJSON {
        guard case .object(var object) = schema else { return schema }
        if let branches = object["anyOf"]?.array {
            let hasNull = branches.contains { $0["type"]?.string == "null" }
            if !hasNull {
                object["anyOf"] = .array(branches + [["type": "null"]])
            }
            return .object(object)
        }
        let typeString = object["type"]?.string
        let needsAnyOf = object["enum"] != nil
            || object["$ref"] != nil
            || object["oneOf"] != nil
            || object["allOf"] != nil
            || typeString == "array"
            || typeString == "object"
        if needsAnyOf {
            return ["anyOf": [.object(object), ["type": "null"]]]
        }
        switch object["type"] {
        case .string(let type)?: object["type"] = [.string(type), "null"]
        case .array(let types)? where !types.contains("null"): object["type"] = .array(types + ["null"])
        default: break
        }
        return .object(object)
    }
}

enum CloudChatPrompt {
    static var system: String {
        """
        \(AgentIdentity.instructions)

        Для показа полей документа, самого файла или вариантов уточнения используй инструмент `show_cards` (в `fields` включай все запрошенные поля, включая `series_number` и `department_code` — карточка сама закроет их маской с открытием касанием). Если документ уже известен из описи, можно сразу показать его через `show_cards` без лишнего поиска.
        \(CloudChatGenUI.skillManifest)
        """
    }

    private static let documentTypes: CloudJSON = .array(DocumentType.allCases.map { .string($0.rawValue) })
    private static let fieldKeys: CloudJSON = .array(FieldKey.order.map { .string($0) })

    /// Инструменты документов, файлов, GenUI-скилла и «Карточек»
    static let tools: CloudJSON = .array((documentTools.array ?? []) + CloudChatFactTools.tools)

    private static let documentTools: CloudJSON = [
        [
            "name": "search_documents",
            "description": "Поиск документов по тексту, названию и владельцу. Возвращает id (d…), вид, папку, владельца, страницу совпадения (page) и выдержку.",
            "parameters": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Слова для поиска"],
                    "types": ["type": "array", "items": ["type": "string", "enum": documentTypes]],
                    "owner": ["type": "string", "description": "Имя владельца документа"],
                ],
                "required": ["query"],
            ],
        ],
        [
            "name": "list_documents",
            "description": "Документы одного вида или одной папки (сначала новые). Возвращает total, shown, has_more и next_offset для пагинации.",
            "parameters": [
                "type": "object",
                "properties": [
                    "type": ["type": "string", "enum": documentTypes],
                    "folder_id": ["type": "string"],
                    "offset": ["type": "integer", "description": "Смещение для следующей страницы списка (по умолчанию 0)"],
                ],
            ],
        ],
        [
            "name": "list_folders",
            "description": "Все доступные папки хранилища: id, название, parent_id (null — верхний уровень), path и число файлов.",
            "parameters": ["type": "object", "properties": [:]],
        ],
        [
            "name": "list_files",
            "description": "Файлы папки: имя, размер, дата добавления. Возвращает total, shown, has_more и next_offset.",
            "parameters": [
                "type": "object",
                "properties": [
                    "folder_id": ["type": "string"],
                    "offset": ["type": "integer", "description": "Смещение для пагинации (по умолчанию 0)"],
                ],
                "required": ["folder_id"],
            ],
        ],
        [
            "name": "get_document",
            "description": "Поля (с confidence/source/verified), метаданные и полный многостраничный текст документа из хранилища с пагинацией. Серия, номер и код подразделения приходят маской.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "id документа, например d42"],
                    "page_from": ["type": "integer", "description": "Начальная страница текста (с 1)"],
                    "page_to": ["type": "integer", "description": "Конечная страница текста (включительно)"],
                    "char_offset": ["type": "integer", "description": "Смещение в символах для дочитывания длинного текста (по умолчанию 0)"],
                    "max_chars": ["type": "integer", "description": "Максимум символов за вызов (по умолчанию 4000, до 12000)"],
                ],
                "required": ["id"],
            ],
        ],
        [
            "name": "view_document",
            "description": "Посмотреть страницы документа из хранилища (d…) картинками в высоком качестве: штампы, отметки, сканы, таблицы и то, чего нет в тексте. До 4 страниц за вызов. Если передать id вложения чата (a…), откроет вложение.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "id документа (d42) или вложения чата (a1)"],
                    "pages": ["type": "array", "items": ["type": "integer"], "description": "Номера страниц с 1; по умолчанию первые 4"],
                ],
                "required": ["id"],
            ],
        ],
        [
            "name": "view_attachment",
            "description": "Посмотреть страницы и текст файла, присланного пользователем в этот чат (a1, a2…): фото, скриншоты, PDF (до 4 страниц за вызов) или продолжение длинного текста через char_offset.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "id вложения чата, например a1"],
                    "pages": ["type": "array", "items": ["type": "integer"], "description": "Номера страниц с 1; по умолчанию первые 4"],
                    "char_offset": ["type": "integer", "description": "Смещение в символах для дочитывания текста вложения"],
                ],
                "required": ["id"],
            ],
        ],
        [
            "name": "list_expiring",
            "description": "Документы, срок которых истекает до указанной даты (по умолчанию — в ближайший год): паспорта, права, полисы, договоры.",
            "parameters": [
                "type": "object",
                "properties": [
                    "before": ["type": "string", "description": "ДД.ММ.ГГГГ"],
                    "offset": ["type": "integer", "description": "Смещение для пагинации"],
                ],
            ],
        ],
        [
            "name": "show_cards",
            "description": "Показать нативные карточки под ответом: fields — поля документа (включай series_number и department_code, если просят реквизиты — карточка закроет их маской), document — сам файл, fileList — список файлов (documentIds), snippet — фрагмент, clarify — варианты на выбор (options: title, query, documentId), expiry — срок действия.",
            "parameters": [
                "type": "object",
                "properties": [
                    "cards": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "type": ["type": "string", "enum": ["fields", "document", "fileList", "snippet", "clarify", "expiry"]],
                                "documentId": ["type": "string"],
                                "documentIds": ["type": "array", "items": ["type": "string"]],
                                "keys": ["type": "array", "items": ["type": "string", "enum": fieldKeys]],
                                "page": ["type": "integer"],
                                "question": ["type": "string"],
                                "options": [
                                    "type": "array",
                                    "items": [
                                        "type": "object",
                                        "properties": [
                                            "title": ["type": "string"],
                                            "query": ["type": "string"],
                                            "documentId": ["type": "string"],
                                        ],
                                        "required": ["title", "query"],
                                    ],
                                ],
                            ],
                            "required": ["type"],
                        ],
                    ],
                ],
                "required": ["cards"],
            ],
        ],
        [
            "name": "propose_field_fix",
            "description": "Предложить исправление поля документа, распознанного с ошибкой (показывает «было → станет»). Поле меняется только после нажатия «Принять». Не вызывай с неизвестным значением.",
            "parameters": [
                "type": "object",
                "properties": [
                    "document_id": ["type": "string", "description": "id документа, например d42"],
                    "key": ["type": "string", "enum": fieldKeys],
                    "value": ["type": "string", "description": "Правильное значение: ФИО полностью или исправленное слово; дата ДД.ММ.ГГГГ"],
                ],
                "required": ["document_id", "key", "value"],
            ],
        ],
        [
            "name": "propose_file_actions",
            "description": "Предложить действия с файлами: сохранить вложение в папку, перенести, переименовать файл или создать папку. Ничего не меняется, пока пользователь не нажмёт «Принять». Не повторяй отклонённое предложение, пока пользователь не попросит снова.",
            "parameters": [
                "type": "object",
                "properties": [
                    "actions": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "action": ["type": "string", "enum": ["save_attachment", "move_files", "rename_file", "create_folder"]],
                                "attachment_id": ["type": "string"],
                                "folder_id": ["type": "string", "description": "id существующей папки назначения"],
                                "new_folder_name": ["type": "string", "description": "Имя новой папки для create_folder, move_files или save_attachment"],
                                "parent_folder_id": [
                                    "type": "string",
                                    "description": "Для create_folder и new_folder_name: id родительской папки; без него — на верхнем уровне",
                                ],
                                "name": ["type": "string", "description": "Новое имя файла для save_attachment или имя папки для create_folder"],
                                "new_name": ["type": "string"],
                                "file": [
                                    "type": "object",
                                    "properties": ["document_id": ["type": "string", "description": "id документа из описи — вместо папки и имени"],
                                                   "folder_id": ["type": "string"], "name": ["type": "string"]],
                                ],
                                "files": [
                                    "type": "array",
                                    "items": [
                                        "type": "object",
                                        "properties": ["document_id": ["type": "string", "description": "id документа из описи — вместо папки и имени"],
                                                       "folder_id": ["type": "string"], "name": ["type": "string"]],
                                    ],
                                ],
                            ],
                            "required": ["action"],
                        ],
                    ],
                    "summary": ["type": "string", "description": "Одна фраза: что будет сделано"],
                ],
                "required": ["actions", "summary"],
            ],
        ],
        [
            "name": "propose_set_owner",
            "description": "Предложить запомнить владельца хранилища, когда пользователь представился («Я Илья») или уточнил, чьи документы — его. Показывает кнопку «Запомнить: это я» под ответом.",
            "parameters": [
                "type": "object",
                "properties": [
                    "full_name": ["type": "string", "description": "Имя или ФИО владельца (как в документах хранилища)"],
                ],
                "required": ["full_name"],
            ],
        ],
        [
            "name": "load_ui_skill",
            "description": "Подгрузить точную спецификацию и примеры нативных интерактивных GenUI-виджетов (калькуляторы, графики, таблицы по хранилищу, формы, сводки) перед вызовом render_ui.",
            "parameters": [
                "type": "object",
                "properties": [
                    "topics": [
                        "type": "array",
                        "items": ["type": "string", "enum": ["calculator", "charts_tables", "form", "dashboard", "all"]],
                        "description": "Нужные темы справки; по умолчанию all",
                    ],
                ],
            ],
        ],
        [
            "name": "render_ui",
            "description": "Показать в ответе чата нативный интерактивный SwiftUI-виджет по спецификации GenUI DSL (сначала при необходимости подгрузи справку через load_ui_skill). Приложение проверит JSON и подставит живые данные из индекса.",
            "parameters": [
                "type": "object",
                "properties": [
                    "spec_json": ["type": "string", "description": "Валидный JSON-объект документа GenUI (version: 1, mode, text, state, computed, blocks)"],
                ],
                "required": ["spec_json"],
            ],
        ],
    ]
}
