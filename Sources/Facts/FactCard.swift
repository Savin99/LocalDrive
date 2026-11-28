import Foundation

// Карточки фактов — то, что владелец просил запомнить, но чего нет ни в одном
// документе: домофон у Камилы, этаж, пароль от Wi-Fi на даче. Поля создаёт
// агент чата или сам владелец в редакторе, см. docs/facts.md

/// Одно поле карточки: «Домофон — 45К1234»
struct FactItem: Identifiable, Codable, Hashable, Sendable {
    /// Вид значения решает, что делает касание: адрес открывает Карты,
    /// ссылка — браузер, телефон — звонок, остальное копируется
    enum Kind: String, Codable, CaseIterable, Sendable {
        case address, link, phone, email, code, text, date, number, wifi, note

        /// Незнакомый вид — от агента или из будущей версии — читается как
        /// текст: иначе одна строка испортила бы чтение всего файла
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: raw) ?? .text
        }

        var title: String {
            switch self {
            case .address: "Адрес"
            case .link: "Ссылка"
            case .phone: "Телефон"
            case .email: "E-mail"
            case .code: "Код"
            case .text: "Текст"
            case .date: "Дата"
            case .number: "Число"
            case .wifi: "Wi-Fi"
            case .note: "Заметка"
            }
        }
    }

    var id: UUID
    var kind: Kind
    /// «Домофон», «Адрес», «Этаж»
    var label: String
    /// «45К1234», «Москва, Тверская 5», «https://…»
    var value: String
    /// Значок, выбранный агентом или владельцем; nil — по виду и подписи
    var symbol: String?

    init(id: UUID = UUID(), kind: Kind, label: String, value: String, symbol: String? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.value = value
        self.symbol = symbol
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, label, value, symbol
    }

    // Поля, которых нет, не роняют чтение: карточки могут прийти от агента
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .text
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
    }

    /// Подпись для экрана: пустая заменяется названием вида
    var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.title : trimmed
    }

    /// Значение без пробелов по краям
    var trimmedValue: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Короткое значение в одну строку — «2», «47», «14.03.2027»: ему место
    /// в ячейке, а не в строке. До 16 знаков: «−2 этаж, место 114» в
    /// половину карточки уже не влезает. Адрес, ссылка, телефон и почта —
    /// всегда строки: у них своё действие касания
    var isCompactValue: Bool {
        switch kind {
        case .address, .link, .phone, .email, .note: return false
        case .code, .text, .date, .number, .wifi:
            let text = trimmedValue
            return !text.isEmpty && text.count <= 16 && !text.contains("\n")
        }
    }

    /// Текст, который читают абзацем: заметка или длинное значение
    var isProse: Bool {
        let text = trimmedValue
        return kind == .note || text.count > 80 || text.contains("\n")
    }
}

/// Карточка: «Дом Камилы» и её поля
struct FactCard: Identifiable, Codable, Hashable, Sendable {
    static let defaultSymbol = "square.text.square.fill"
    /// Цвет карточки, у которой его нет в файле. Новая карточка без цвета
    /// берёт подходящий по теме, см. `FactSymbols.suggestedColor`
    static let defaultColor = "indigo"

    /// Как нарисовать карточку. Выбирает агент или владелец в редакторе.
    /// `auto` — по содержимому, поэтому и карточки из прежних версий сразу
    /// выглядят по-новому. Незнакомое имя (от агента или из будущей версии)
    /// читается как `auto`: иначе одна карточка испортила бы чтение файла
    enum Style: String, Codable, CaseIterable, Sendable {
        /// По полям: код или Wi-Fi — «Акцент», текст — «Заметка», короткие
        /// поля — «Компакт», остальное — «Минимал», см. `automaticStyle`
        case auto
        /// Подпись над значением, воздух вместо линий и плиток
        case minimal
        /// Главное значение — крупно и копируется касанием, короткие поля —
        /// строкой под ним, адрес и ссылки — строками
        case hero
        /// Короткие поля — сеткой в две колонки, длинные — строками
        case compact
        /// Спокойный абзац для памяток и заметок
        case note

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Style(rawValue: raw) ?? .auto
        }

        /// Название в редакторе
        var title: String {
            switch self {
            case .auto: "Авто"
            case .minimal: "Минимал"
            case .hero: "Акцент"
            case .compact: "Компакт"
            case .note: "Заметка"
            }
        }

        /// Значок в редакторе; все проверены тестом существования
        /// (`FactSymbols.allNames`)
        var symbol: String {
            switch self {
            case .auto: "sparkles"
            case .minimal: "text.alignleft"
            case .hero: "textformat.size.larger"
            case .compact: "square.grid.2x2"
            case .note: "text.quote"
            }
        }
    }

    var id: UUID
    /// «Дом Камилы»
    var title: String
    /// Короткий контекст под названием: «Москва, Тверская 5», «Загородный
    /// дом». nil — шапка в одну строку
    var subtitle: String?
    /// Значок SF Symbols, например "house.fill"
    var symbol: String
    /// Имя цвета из палитры папок `Theme.palette`
    var color: String
    /// Вид карточки, `auto` — по содержимому
    var style: Style
    var items: [FactItem]
    var createdAt: Date
    var updatedAt: Date

    /// `color: nil` — цвет по теме карточки: дом — бирюзовый, машина —
    /// оранжевый, Wi-Fi — синий (`FactSymbols.suggestedColor`)
    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String? = nil,
        symbol: String = FactCard.defaultSymbol,
        color: String? = nil,
        style: Style = .auto,
        items: [FactItem],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subtitle = Self.cleanSubtitle(subtitle)
        self.symbol = symbol
        self.color = color ?? FactSymbols.suggestedColor(title: title, symbol: symbol, items: items)
        self.style = style
        self.items = items
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, symbol, color, style, items, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        // Новые поля читаются мягко: подпись-число или вид-объект от агента
        // не должны отправить весь facts.json в «испорченные»
        subtitle = Self.cleanSubtitle((try? container.decodeIfPresent(String.self, forKey: .subtitle)) ?? nil)
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol) ?? Self.defaultSymbol
        color = try container.decodeIfPresent(String.self, forKey: .color) ?? Self.defaultColor
        style = (try? container.decodeIfPresent(Style.self, forKey: .style)) ?? .auto
        items = try container.decodeIfPresent([FactItem].self, forKey: .items) ?? []
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// Карточка без подписи и вида записывается так же, как в версии 1:
    /// файл не меняется, пока новыми полями не пользуются
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(subtitle, forKey: .subtitle)
        try container.encode(symbol, forKey: .symbol)
        try container.encode(color, forKey: .color)
        if style != .auto { try container.encode(style, forKey: .style) }
        try container.encode(items, forKey: .items)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Пустая подпись — её нет
    static func cleanSubtitle(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// «Дом Камилы», подпись, если есть, и поля строками «Домофон: 45К1234» —
    /// для «Скопировать всё» и «Поделиться»
    var plainText: String {
        let lines = items
            .filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.displayLabel): \($0.value)" }
        return ([title] + [subtitle].compactMap { $0 } + lines).joined(separator: "\n")
    }
}

// MARK: - Вид по содержимому

extension FactCard {
    /// Поля со значением: пустые карточка не показывает
    var visibleItems: [FactItem] {
        items.filter { !$0.trimmedValue.isEmpty }
    }

    /// Вид, которым карточка рисуется: выбранный или подобранный по полям
    var resolvedStyle: Style {
        style == .auto ? Self.automaticStyle(for: visibleItems) : style
    }

    /// Главное поле «Акцента»: первый код или Wi-Fi, иначе первое короткое
    /// поле без своего действия — у машины это обычно госномер. Адрес или
    /// ссылка крупным шрифтом не читаются, поэтому они — в последнюю очередь
    var heroItem: FactItem? {
        let items = visibleItems
        let opens: Set<FactItem.Kind> = [.address, .link, .phone, .email]
        return Self.heroCandidate(in: items)
            ?? items.first { !$0.isProse && !opens.contains($0.kind) && $0.trimmedValue.count <= 32 }
            ?? items.first { !$0.isProse }
            ?? items.first
    }

    /// Подбор вида — по порядку правил:
    /// - текста абзацами не меньше половины — «Заметка»;
    /// - есть код или пароль Wi-Fi в одну строку — «Акцент»: его ищут первым;
    /// - коротких полей не меньше двух и не меньше половины — «Компакт»;
    /// - иначе — «Минимал»
    static func automaticStyle(for items: [FactItem]) -> Style {
        guard !items.isEmpty else { return .minimal }
        let prose = items.filter(\.isProse).count
        if prose > 0, prose * 2 >= items.count { return .note }
        if heroCandidate(in: items) != nil { return .hero }
        let short = items.filter(\.isCompactValue).count
        if short >= 2, short * 2 >= items.count { return .compact }
        return .minimal
    }

    /// Код или Wi-Fi, который поместится крупно: одна строка, до 32 знаков.
    /// Из нескольких — пароль, PIN или код: у Wi-Fi важнее пароль, чем имя сети
    static func heroCandidate(in items: [FactItem]) -> FactItem? {
        let candidates = items.filter { item in
            let text = item.trimmedValue
            return (item.kind == .code || item.kind == .wifi)
                && !text.isEmpty && text.count <= 32 && !text.contains("\n")
        }
        return candidates.first { isSecretLabel($0.label) } ?? candidates.first
    }

    private static let secretWords: Set<String> = ["пароль", "password", "пин", "pin", "пинкод", "код", "шифр"]

    /// «Пароль», «Пароля», «PIN», «Код калитки» — то, что вводят
    private static func isSecretLabel(_ label: String) -> Bool {
        SearchText.tokens(in: label).contains { token in
            secretWords.contains(token.word) || token.word.hasPrefix("парол")
        }
    }
}
