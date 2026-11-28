import UIKit

// Значки и цвета карточек и полей. Агент может выбрать значок сам; если не
// выбрал или выбрал несуществующий — значок подбирается по подписи
// («Домофон» → звонок), затем по виду поля. Цвет, который не выбрали, —
// по теме карточки (`suggestedColor`). Все имена значков здесь проверены
// тестом на iOS 26: `UIImage(systemName:)` их находит
enum FactSymbols {
    /// Значок поля: выбранный → по подписи → по виду
    static func symbol(for item: FactItem) -> String {
        if let chosen = item.symbol, isAvailable(chosen) { return chosen }
        return defaultSymbol(kind: item.kind, label: item.label)
    }

    /// Значок без выбора агента: по подписи, иначе по виду
    static func defaultSymbol(kind: FactItem.Kind, label: String) -> String {
        labelSymbol(label) ?? kindSymbol(kind)
    }

    /// Значок у подписи поля в карточке: выбранный или по подписи, а по виду —
    /// только если он что-то говорит. «≡» у текста, «#» у числа и листок у
    /// заметки одинаковы у всех полей — в карточке их нет
    static func labelGlyph(for item: FactItem) -> String? {
        if let chosen = item.symbol, isAvailable(chosen) { return chosen }
        if let byLabel = labelSymbol(item.label) { return byLabel }
        switch item.kind {
        case .text, .number, .note: return nil
        default: return kindSymbol(item.kind)
        }
    }

    /// Значок карточки: выбранный, если такой есть в системе
    static func symbol(for card: FactCard) -> String {
        isAvailable(card.symbol) ? card.symbol : FactCard.defaultSymbol
    }

    static func kindSymbol(_ kind: FactItem.Kind) -> String {
        switch kind {
        case .address: "mappin.and.ellipse"
        case .link: "link"
        case .phone: "phone.fill"
        case .email: "envelope.fill"
        case .code: "number.square.fill"
        case .text: "text.alignleft"
        case .date: "calendar"
        case .number: "number"
        case .wifi: "wifi"
        case .note: "note.text"
        }
    }

    /// Значок по подписи: первое правило, слово которого есть в подписи.
    /// Порядок важен: «Код домофона» — это домофон, а не просто код
    static func labelSymbol(_ label: String) -> String? {
        let words = SearchText.tokens(in: label).map(\.word)
        guard !words.isEmpty else { return nil }
        for rule in labelRules where rule.keywords.contains(where: { keyword in
            words.contains { matches($0, keyword: keyword) }
        }) {
            return rule.symbol
        }
        return nil
    }

    /// Короткие ключи («кв», «wi») — только целым словом, длинные — началом
    /// слова: «этаж» подходит к «этаже», «домофон» — к «домофона»
    private static func matches(_ word: String, keyword: String) -> Bool {
        word == keyword || (keyword.count >= 4 && word.hasPrefix(keyword))
    }

    struct LabelRule: Sendable {
        let keywords: [String]
        let symbol: String
    }

    static let labelRules: [LabelRule] = [
        .init(keywords: ["домофон", "интерком", "intercom", "звонок"], symbol: "bell.and.waves.left.and.right.fill"),
        .init(keywords: ["wifi", "wi", "вайфай", "вай", "роутер", "интернет"], symbol: "wifi"),
        .init(keywords: ["подъезд", "парадная", "вход"], symbol: "door.left.hand.open"),
        .init(keywords: ["квартира", "кв", "апартаменты", "комната"], symbol: "door.left.hand.closed"),
        .init(keywords: ["этаж"], symbol: "stairs"),
        .init(keywords: ["ворота", "калитка", "шлагбаум", "гараж"], symbol: "door.garage.closed"),
        .init(keywords: ["парковка", "паркинг", "машиноместо"], symbol: "parkingsign.circle.fill"),
        .init(keywords: ["машина", "авто", "автомобиль", "госномер"], symbol: "car.fill"),
        .init(keywords: ["пароль", "password", "пин", "pin"], symbol: "lock.fill"),
        .init(keywords: ["ключ", "ключи"], symbol: "key.fill"),
        // Связь раньше адреса: «Городской телефон» — телефон, а не место
        .init(keywords: ["телефон", "тел", "мобильный", "phone"], symbol: "phone.fill"),
        .init(keywords: ["email", "mail", "почта", "имейл", "емейл"], symbol: "envelope.fill"),
        .init(keywords: ["ссылка", "сайт", "url", "link"], symbol: "link"),
        .init(keywords: ["метро", "станция"], symbol: "tram.fill"),
        .init(keywords: ["дом"], symbol: "house.fill"),
        .init(keywords: ["адрес", "улица", "город", "место"], symbol: "mappin.and.ellipse"),
        .init(keywords: ["рождения", "рожд"], symbol: "gift.fill"),
        .init(keywords: ["дата", "срок", "день"], symbol: "calendar"),
        .init(keywords: ["время", "часы", "график"], symbol: "clock.fill"),
        .init(keywords: ["врач", "доктор", "клиника", "больница"], symbol: "stethoscope"),
        .init(keywords: ["карта", "счет", "банк", "реквизиты"], symbol: "creditcard.fill"),
        .init(keywords: ["имя", "контакт", "консьерж", "охрана"], symbol: "person.fill"),
        .init(keywords: ["питомец", "собака", "кошка"], symbol: "pawprint.fill"),
        .init(keywords: ["заметка", "примечание", "комментарий"], symbol: "note.text"),
        .init(keywords: ["код", "шифр", "комбинация"], symbol: "number.square.fill"),
        // Ниже — реже встречающиеся подписи: они не перебивают правила выше
        .init(keywords: ["осаго", "каско", "страховка", "полис"], symbol: "checkmark.shield.fill"),
        .init(keywords: ["логин", "login", "аккаунт", "учетная"], symbol: "person.crop.circle"),
        .init(keywords: ["пропуск", "бейдж"], symbol: "person.text.rectangle"),
        // Не «свет»: длинные ключи сравниваются началом слова, и «Светлана» стала бы молнией
        .init(keywords: ["счетчик", "электричество", "электросчетчик"], symbol: "bolt.fill"),
    ]

    /// Значок справа в строке: что сделает касание. Контурные и без
    /// подложки — строка не должна выглядеть кнопкой настроек
    static func actionGlyph(for action: FactItemAction) -> String {
        switch action {
        case .openMaps: "map"
        case .openLink: "arrow.up.right"
        case .call: "phone"
        case .mail: "envelope"
        case .copy: "doc.on.doc"
        }
    }

    // Значки карточки на выбор: дом, люди, машина, связь, работа, здоровье, поездки
    static let cardChoices: [String] = [
        "house.fill", "building.2.fill", "door.left.hand.closed", "key.fill",
        "lock.fill", "person.fill", "person.2.fill", "figure.2.and.child.holdinghands",
        "heart.fill", "gift.fill", "car.fill", "parkingsign.circle.fill",
        "fuelpump.fill", "wifi", "tv.fill", "briefcase.fill",
        "building.columns.fill", "graduationcap.fill", "cross.case.fill", "stethoscope",
        "pills.fill", "airplane", "suitcase.fill", "bed.double.fill",
        "fork.knife", "cart.fill", "creditcard.fill", "pawprint.fill",
        "leaf.fill", "dumbbell.fill", "star.fill", "figure.child",
        "bicycle", "wrench.and.screwdriver.fill", "book.fill", FactCard.defaultSymbol,
    ]

    /// Значки поля на выбор: по видам и подписям, без повторов
    static let itemChoices: [String] = {
        var seen = Set<String>()
        let all = FactItem.Kind.allCases.map(kindSymbol) + labelRules.map(\.symbol)
        return all.filter { seen.insert($0).inserted }
    }()

    /// Все имена, которые этот файл может вернуть, и значки видов карточки —
    /// для теста существования
    static var allNames: Set<String> {
        Set(cardChoices + itemChoices + FactItem.Kind.allCases.map(kindSymbol))
            .union(FactItemAction.allCases.map(actionGlyph))
            .union(FactCard.Style.allCases.map(\.symbol))
    }

    /// Есть ли такой значок в системе: агент может выдумать имя
    static func isAvailable(_ name: String) -> Bool {
        !name.isEmpty && UIImage(systemName: name) != nil
    }

    // MARK: - Цвет по теме

    /// Правило цвета: основы слов (Snowball, как в поиске) — «даче» и «дача»
    /// совпадают, «Домодедово» и «дом» — нет
    struct ColorRule: Sendable {
        let stems: Set<String>
        let color: String

        init(_ keywords: [String], color: String) {
            stems = Set(keywords.map { SearchText.stem(SearchText.normalize($0)) })
            self.color = color
        }

        func matches(_ tokens: [SearchToken]) -> Bool {
            tokens.contains { stems.contains($0.stem) || stems.contains($0.word) }
        }
    }

    /// Спокойные цвета палитры по темам, как советует инструкция агенту:
    /// дом — бирюзовый, дача — зелёный, машина и коды — оранжевый, связь —
    /// синий, работа и реквизиты — графит. Порядок важен: «Wi-Fi на даче» —
    /// дача, «Wi-Fi дома» — связь, «Дом Камилы» — дом
    static let colorRules: [ColorRule] = [
        .init(["дача", "сад", "огород", "участок", "снт", "лес", "баня"], color: "green"),
        .init(["wifi", "wi", "вайфай", "интернет", "роутер", "сеть", "связь", "провайдер", "модем"], color: "blue"),
        .init(["дом", "квартира", "кв", "домофон", "подъезд", "этаж", "жильё", "апартаменты", "комната", "соседи", "консьерж"], color: "teal"),
        .init(["машина", "авто", "автомобиль", "госномер", "парковка", "паркинг", "гараж", "шлагбаум", "ворота", "калитка", "осаго", "каско"], color: "orange"),
        .init(["работа", "офис", "реквизиты", "инн", "кпп", "огрн", "бик", "банк", "счёт", "пропуск", "компания", "ооо", "ип", "налог"], color: "graphite"),
        .init(["врач", "доктор", "клиника", "больница", "поликлиника", "логопед", "стоматолог", "здоровье", "аптека", "анализы", "лекарства"], color: "pink"),
        .init(["рождения", "подарок", "семья", "мама", "папа", "бабушка", "дедушка", "друг", "подруга", "няня", "школа", "праздник"], color: "purple"),
        .init(["поездка", "отель", "гостиница", "рейс", "билет", "виза", "отпуск", "путешествие", "аэропорт", "вокзал"], color: "indigo"),
    ]

    /// Цвет по значку, если ни название, ни подписи не подсказали. Имя
    /// сравнивается целыми частями: «car» — это «car.fill», но не «cart.fill»
    private static let symbolColors: [(prefix: String, color: String)] = [
        ("leaf", "green"), ("tree", "green"), ("camera.macro", "green"),
        // Не «key»: ключ ставит разбор «запомни» любой карточке с кодом, а коды — оранжевые
        ("house", "teal"), ("building.2", "teal"), ("door", "teal"), ("stairs", "teal"), ("bed", "teal"),
        ("car", "orange"), ("fuelpump", "orange"), ("parkingsign", "orange"), ("bicycle", "orange"), ("pawprint", "orange"),
        ("wifi", "blue"), ("antenna", "blue"), ("network", "blue"), ("tv", "blue"), ("globe", "blue"),
        ("briefcase", "graphite"), ("building.columns", "graphite"), ("creditcard", "graphite"), ("banknote", "graphite"),
        ("wrench", "graphite"), ("lock", "graphite"),
        ("heart", "pink"), ("cross", "pink"), ("stethoscope", "pink"), ("pills", "pink"),
        ("person", "purple"), ("figure", "purple"), ("gift", "purple"), ("graduationcap", "purple"), ("book", "purple"),
        ("airplane", "indigo"), ("suitcase", "indigo"),
    ]

    /// Цвет новой карточки, если его не выбрали ни агент, ни владелец: по
    /// названию, затем по подписям полей, по значку и по видам полей. Ничего
    /// не подошло — индиго, как у новой папки
    static func suggestedColor(title: String, symbol: String? = nil, items: [FactItem] = []) -> String {
        if let color = ruleColor(for: title) { return color }
        if let color = ruleColor(for: items.map(\.label).joined(separator: " ")) { return color }
        if let symbol, let color = symbolColors.first(where: { symbol == $0.prefix || symbol.hasPrefix($0.prefix + ".") })?.color {
            return color
        }
        if items.contains(where: { $0.kind == .wifi }) { return "blue" }
        if items.contains(where: { $0.kind == .code }) { return "orange" }
        if items.contains(where: { $0.kind == .address }) { return "teal" }
        return FactCard.defaultColor
    }

    private static func ruleColor(for text: String) -> String? {
        let tokens = SearchText.tokens(in: text)
        guard !tokens.isEmpty else { return nil }
        return colorRules.first { $0.matches(tokens) }?.color
    }
}
