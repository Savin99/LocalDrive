import Foundation

// Инструменты облачного чата для «Карточек»: найти карточку, показать её и
// предложить новую или правку. Как и с файлами, модель только предлагает —
// в «Карточки» черновик попадает по «Сохранить». Значения карточек модель
// видит: их человек сам записал для чата, а облачный чат он включил сам.
// Оформление — тоже её: цвет палитры, вид, значок SF Symbol и подпись; что
// не подошло, заменяется подбором по теме, а не ломает черновик
@MainActor
enum CloudChatFactTools {
    static let names: Set<String> = ["find_fact_cards", "show_fact_card", "propose_fact_card"]

    /// Сколько карточек отдаёт один вызов find_fact_cards; дальше — offset
    static let pageSize = 20
    /// Сколько карточек входит в опись в инструкции; остальные — через поиск
    static let indexLimit = 100

    static func run(_ name: String, arguments: CloudJSON, facts: FactStore?, cards: inout [ChatCard]) -> CloudJSON {
        guard let facts else { return ["error": "«Карточки» недоступны"] }
        switch name {
        case "find_fact_cards":
            return find(arguments, facts: facts)
        case "show_fact_card":
            guard let raw = arguments["id"]?.string, let card = facts.card(id: decodeID(raw) ?? UUID()) else {
                return ["error": "Нет такой карточки"]
            }
            let labels = Set((arguments["labels"]?.array ?? []).compactMap(\.string).map { $0.lowercased() })
            let items = card.items.filter { labels.contains($0.label.lowercased()) }.map(\.id)
            cards.append(.fact(id: card.id, items: items))
            return ["shown": .string(encodeID(card.id))]
        case "propose_fact_card":
            guard let draft = draft(from: arguments, facts: facts) else {
                return ["error": "Нужны название и хотя бы одно поле со значением"]
            }
            cards.append(.factProposal(draft))
            return ["proposed": .string(encodeID(draft.id)), "note": "Карточка показана. Сохранит её человек кнопкой."]
        default:
            return ["error": .string("Нет такого инструмента: \(name)")]
        }
    }

    /// Страница найденного с честным покрытием: сколько всего, сколько
    /// показано и есть ли ещё — модель не должна принять первые 20 за все
    private static func find(_ arguments: CloudJSON, facts: FactStore) -> CloudJSON {
        let query = arguments["query"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let found = query.isEmpty ? facts.cards : facts.search(query)
        let offset = min(max(arguments["offset"]?.int ?? 0, 0), found.count)
        let page = Array(found.dropFirst(offset).prefix(pageSize))
        let hasMore = offset + page.count < found.count
        var result: [String: CloudJSON] = [
            "total": .number(Double(found.count)),
            "offset": .number(Double(offset)),
            "shown": .number(Double(page.count)),
            "has_more": .bool(hasMore),
            "cards": .array(page.map(describe)),
        ]
        if hasMore { result["next_offset"] = .number(Double(offset + page.count)) }
        return .object(result)
    }

    /// Опись карточек для инструкции: «f… · Дом Камилы · адрес, домофон, этаж» —
    /// без значений: их модель берёт инструментом, когда спросят. Больше
    /// сотни — последняя строка говорит, сколько не вошло
    static func index(_ facts: FactStore?) -> String {
        guard let facts, !facts.cards.isEmpty else { return "" }
        var lines = facts.cards.prefix(indexLimit).map { card in
            "\(encodeID(card.id)) · \(card.title) · " + card.items.map(\.label).joined(separator: ", ")
        }
        let rest = facts.cards.count - indexLimit
        if rest > 0 {
            lines.append("… и ещё \(pluralize(rest, "карточка", "карточки", "карточек")) (используй find_fact_cards)")
        }
        return lines.joined(separator: "\n")
    }

    static func encodeID(_ id: UUID) -> String { "f\(id.uuidString)" }

    static func decodeID(_ raw: String) -> UUID? {
        UUID(uuidString: raw.hasPrefix("f") ? String(raw.dropFirst()) : raw)
    }

    /// Карточка для модели — со значениями и оформлением: правка, которая
    /// их не повторит, оформление не потеряет (см. `draft`)
    private static func describe(_ card: FactCard) -> CloudJSON {
        var object: [String: CloudJSON] = [
            "id": .string(encodeID(card.id)),
            "title": .string(card.title),
            "symbol": .string(card.symbol),
            "color": .string(card.color),
            "style": .string(card.style.rawValue),
            "items": .array(card.items.map { item in
                var described: [String: CloudJSON] = [
                    "kind": .string(item.kind.rawValue),
                    "label": .string(item.label),
                    "value": .string(item.value),
                ]
                if let symbol = item.symbol { described["symbol"] = .string(symbol) }
                return .object(described)
            }),
        ]
        if let subtitle = card.subtitle { object["subtitle"] = .string(subtitle) }
        return .object(object)
    }

    /// Черновик из аргументов. Значок, которого нет в SF Symbols, заменяется
    /// значком по виду поля; вид поля не из списка — текст; цвет не из
    /// палитры — цвет по теме; вид карточки не из списка — «Авто». В правке
    /// всё, что модель не прислала (null или пусто), остаётся прежним
    static func draft(from arguments: CloudJSON, facts: FactStore) -> FactCard? {
        let title = arguments["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let items: [FactItem] = (arguments["items"]?.array ?? []).compactMap { raw in
            let value = raw["value"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = raw["label"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !value.isEmpty, !label.isEmpty else { return nil }
            let kind = raw["kind"]?.string.flatMap(FactItem.Kind.init(rawValue:)) ?? .text
            let symbol = raw["symbol"]?.string.flatMap { FactSymbols.isAvailable($0) ? $0 : nil }
            return FactItem(kind: kind, label: label, value: value, symbol: symbol)
        }
        guard !title.isEmpty, !items.isEmpty else { return nil }

        let symbol = arguments["symbol"]?.string.flatMap { FactSymbols.isAvailable($0) ? $0 : nil }
        let subtitle = FactCard.cleanSubtitle(arguments["subtitle"]?.string)
        let color = arguments["color"]?.string.flatMap { name in
            Theme.palette.contains { $0.name == name } ? name : nil
        }
        let style = arguments["style"]?.string.flatMap(FactCard.Style.init(rawValue:))

        // Правка существующей карточки — тот же id, «Сохранить» её обновит
        if let raw = arguments["id"]?.string, let id = decodeID(raw), var existing = facts.card(id: id) {
            existing.title = title
            existing.items = items
            if let symbol { existing.symbol = symbol }
            if let subtitle { existing.subtitle = subtitle }
            if let color { existing.color = color }
            if let style { existing.style = style }
            return existing
        }
        let cardSymbol = symbol ?? FactDraftParser.symbol(for: items)
        return FactCard(
            title: title,
            subtitle: subtitle,
            symbol: cardSymbol,
            color: color ?? FactSymbols.suggestedColor(title: title, symbol: cardSymbol, items: items),
            style: style ?? .auto,
            items: items
        )
    }

    static let instruction = """
    «Карточки» — сохранённые пользователем заметки вне документов (адреса, домофоны, Wi-Fi, коды); работай с ними через find_fact_cards, show_fact_card и propose_fact_card. Оформляй карточку сам, спокойно и минималистично: color — по теме (teal или green — дом и дача, orange — машина и коды, blue — Wi-Fi и связь, graphite — работа и реквизиты), style — auto, если не уверен, symbol — SF Symbol темы, subtitle — короткий контекст («Загородный дом»), не повтор полей.
    """

    /// Цвета — имена палитры папок, виды — `FactCard.Style`
    private static let colorNames: CloudJSON = .array(Theme.palette.map { .string($0.name) })
    private static let styleNames: CloudJSON = .array(FactCard.Style.allCases.map { .string($0.rawValue) })

    static let tools: [CloudJSON] = [
        [
            "name": "find_fact_cards",
            "description": "Найти карточки «Карточек» по словам: название, подписи и значения полей. Пустой запрос — все. Отдаёт до 20 карточек: total — сколько найдено всего, has_more и next_offset — есть ли ещё и с какого offset продолжить.",
            "parameters": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"],
                    "offset": ["type": "integer", "description": "Сколько найденных пропустить: 0 — с начала, next_offset — следующая страница"],
                ],
                "required": ["query"],
            ],
        ],
        [
            "name": "show_fact_card",
            "description": "Показать карточку человеку. labels — подписи полей, о которых спросили: они будут подсвечены.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "id карточки, f…"],
                    "labels": ["type": "array", "items": ["type": "string"]],
                ],
                "required": ["id"],
            ],
        ],
        [
            "name": "propose_fact_card",
            "description": "Предложить новую карточку или правку существующей — сразу, с полями из сказанного; недостающих (адреса, этажа) не требуй. Ничего не сохраняется, пока человек не нажмёт «Сохранить». В правке оформление, которое не прислано, остаётся прежним.",
            "parameters": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "id существующей карточки, если это правка"],
                    "title": ["type": "string"],
                    "subtitle": ["type": "string", "description": "Короткий контекст под названием: «Москва, Тверская 5», «Загородный дом». Не повторяй поля"],
                    "symbol": ["type": "string", "description": "SF Symbol карточки: house.fill, leaf.fill, car.fill, wifi, briefcase.fill"],
                    "color": [
                        "type": "string",
                        "enum": colorNames,
                        "description": "Спокойный цвет темы: teal или green — дом и дача, orange — машина и коды, blue — Wi-Fi и связь, graphite — работа и реквизиты, pink — здоровье, purple — люди и праздники, indigo — поездки",
                    ],
                    "style": [
                        "type": "string",
                        "enum": styleNames,
                        "description": "auto — по полям (если не уверен); hero — одно главное значение крупно (домофон, пароль Wi-Fi, госномер) и короткие поля под ним; compact — много коротких полей сеткой; note — текст, памятка; minimal — подпись над значением",
                    ],
                    "items": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "kind": ["type": "string", "enum": ["address", "link", "phone", "email", "code", "text", "date", "number", "wifi", "note"]],
                                "label": ["type": "string"],
                                "value": ["type": "string"],
                                "symbol": ["type": "string", "description": "SF Symbol поля"],
                            ],
                            "required": ["kind", "label", "value"],
                        ],
                    ],
                ],
                "required": ["title", "items"],
            ],
        ],
    ]
}
