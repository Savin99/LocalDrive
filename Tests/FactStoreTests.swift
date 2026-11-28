import XCTest
@testable import LocalDrive

@MainActor
final class FactStoreTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUp() async throws {
        root = fm.temporaryDirectory.appendingPathComponent("FactStoreTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        if let root { try? fm.removeItem(at: root) }
        root = nil
    }

    private var fileURL: URL { root.appendingPathComponent(FactStore.fileName) }

    private func kamila(updatedAt: Date = Date()) -> FactCard {
        FactCard(
            title: "Дом Камилы",
            symbol: "house.fill",
            color: "teal",
            items: [
                FactItem(kind: .code, label: "Домофон", value: "45К1234"),
                FactItem(kind: .number, label: "Этаж", value: "3"),
                FactItem(kind: .address, label: "Адрес", value: "Москва, Тверская 5"),
            ],
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }

    // MARK: - Изменения

    func testAddUpdateDeleteAndLookup() throws {
        let store = FactStore(rootURL: root)
        XCTAssertTrue(store.cards.isEmpty)

        let card = kamila()
        store.add(card)
        XCTAssertEqual(store.cards.map(\.id), [card.id])
        XCTAssertEqual(store.card(id: card.id), card)

        // Повторное добавление того же id — замена, а не дубль
        store.add(card)
        XCTAssertEqual(store.cards.count, 1)

        var edited = card
        edited.title = "Квартира Камилы"
        edited.createdAt = Date(timeIntervalSince1970: 0)
        store.update(edited)
        let stored = try XCTUnwrap(store.card(id: card.id))
        XCTAssertEqual(stored.title, "Квартира Камилы")
        XCTAssertEqual(stored.createdAt, card.createdAt, "Дата создания не должна меняться правкой")
        XCTAssertGreaterThanOrEqual(stored.updatedAt, card.updatedAt)

        store.delete(id: card.id)
        XCTAssertNil(store.card(id: card.id))
        XCTAssertTrue(store.cards.isEmpty)
    }

    func testUpdateOfUnknownCardDoesNothing() {
        let store = FactStore(rootURL: root)
        store.update(kamila())
        XCTAssertTrue(store.cards.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: fileURL.path))
    }

    func testCardsAreNewestUpdatedFirst() throws {
        let store = FactStore(rootURL: root)
        let old = FactCard(title: "Дача", items: [FactItem(kind: .wifi, label: "Wi-Fi", value: "dacha123")],
                           createdAt: Date(timeIntervalSince1970: 1_000), updatedAt: Date(timeIntervalSince1970: 1_000))
        let new = FactCard(title: "Офис", items: [FactItem(kind: .text, label: "Охрана", value: "пропуск 12")],
                           createdAt: Date(timeIntervalSince1970: 2_000), updatedAt: Date(timeIntervalSince1970: 2_000))
        store.add(old)
        store.add(new)
        XCTAssertEqual(store.cards.map(\.title), ["Офис", "Дача"])

        // Правка поднимает карточку наверх
        store.update(old)
        XCTAssertEqual(store.cards.map(\.title), ["Дача", "Офис"])
    }

    func testRevisionGrowsOnEveryChange() {
        let store = FactStore(rootURL: root)
        let start = store.revision
        let card = kamila()
        store.add(card)
        store.update(card)
        store.delete(id: card.id)
        XCTAssertEqual(store.revision, start + 3)
    }

    // MARK: - Диск

    func testPersistenceRoundTripKeepsEverything() throws {
        let store = FactStore(rootURL: root)
        var card = kamila(updatedAt: Date(timeIntervalSince1970: 1_234_567.891))
        card.items[0].symbol = "bell.fill"
        store.add(card)

        let reopened = FactStore(rootURL: root)
        XCTAssertEqual(reopened.cards, [card], "Карточка после перезапуска должна совпадать до поля и миллисекунды")
    }

    /// Класс защиты файла. Симулятор его не сообщает (замер: nil даже у
    /// файла, записанного с `.completeFileProtection`) — тогда проверка
    /// пропускается, а не считается пройденной
    private func protection(of url: URL) throws -> FileProtectionType? {
        let control = root.appendingPathComponent("control-\(UUID().uuidString)")
        try Data("x".utf8).write(to: control, options: [.atomic, .completeFileProtection])
        defer { try? fm.removeItem(at: control) }
        guard try fm.attributesOfItem(atPath: control.path)[.protectionKey] != nil else {
            throw XCTSkip("Симулятор не сообщает класс защиты файлов — проверяется только на iPhone")
        }
        return try fm.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType
    }

    func testFileIsWrittenWithCompleteProtection() throws {
        let store = FactStore(rootURL: root)
        store.add(kamila())
        // Пропуск бросается вне XCTAssertEqual: внутри он считался бы ошибкой
        let protection = try protection(of: fileURL)
        XCTAssertEqual(protection, .complete)
    }

    func testFileHasVersionedFormat() throws {
        // Файл — JSON с версией: формат можно развивать без потери данных
        let store = FactStore(rootURL: root)
        store.add(kamila())
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 1)
        XCTAssertEqual((object?["cards"] as? [Any])?.count, 1)
    }

    func testReloadPicksUpChangesMadeOnDisk() throws {
        let store = FactStore(rootURL: root)
        store.add(kamila())
        // Другая копия хранилища пишет в тот же файл — как восстановление из копии
        let other = FactStore(rootURL: root)
        other.delete(id: try XCTUnwrap(other.cards.first).id)

        XCTAssertEqual(store.cards.count, 1)
        store.reload()
        XCTAssertTrue(store.cards.isEmpty)
    }

    func testRestoreNotificationReloadsCards() throws {
        let store = FactStore(rootURL: root)
        let other = FactStore(rootURL: root)
        other.add(kamila())
        XCTAssertTrue(store.cards.isEmpty)

        NotificationCenter.default.post(name: .vaultDidRestore, object: nil)
        XCTAssertEqual(store.cards.map(\.title), ["Дом Камилы"])
    }

    func testDamagedFileIsMovedAsideNotOverwritten() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{ испорчено".utf8).write(to: fileURL)

        let store = FactStore(rootURL: root)
        XCTAssertTrue(store.cards.isEmpty)
        let names = try fm.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("facts.damaged-") }, "Испорченный файл должен остаться рядом: \(names)")

        store.add(kamila())
        XCTAssertEqual(FactStore(rootURL: root).cards.count, 1)
    }

    func testUnknownKindAndMissingFieldsDecodeGracefully() throws {
        let json = """
        {"version": 1, "cards": [{"title": "Машина", "items": [
            {"kind": "licensePlate", "label": "Номер", "value": "А123ВС77"},
            {"label": "Парковка", "value": "-2, место 14"}
        ]}]}
        """
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fileURL)

        let card = try XCTUnwrap(FactStore(rootURL: root).cards.first)
        XCTAssertEqual(card.title, "Машина")
        XCTAssertEqual(card.symbol, FactCard.defaultSymbol)
        XCTAssertEqual(card.color, FactCard.defaultColor)
        XCTAssertEqual(card.items.map(\.kind), [.text, .text])
        XCTAssertEqual(card.items.map(\.value), ["А123ВС77", "-2, место 14"])
    }

    // MARK: - Подпись и вид: обратная совместимость с версией 1

    /// Файл первой версии: ни подписи, ни вида. Читается без потерь, а
    /// перезапись не добавляет новых ключей — файл остаётся файлом версии 1
    func testVersionOneFileReadsAndStaysVersionOne() throws {
        let json = """
        {"version": 1, "cards": [{"id": "6F1C2E9A-4B1D-4F6B-9C3A-1A2B3C4D5E6F", "title": "Дом Камилы",
          "symbol": "house.fill", "color": "teal", "createdAt": 100, "updatedAt": 200,
          "items": [{"id": "0B1C2D3E-4F50-6172-8394-A5B6C7D8E9F0", "kind": "code", "label": "Домофон", "value": "45К1234"}]}]}
        """
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fileURL)

        let store = FactStore(rootURL: root)
        let card = try XCTUnwrap(store.cards.first)
        XCTAssertNil(card.subtitle)
        XCTAssertEqual(card.style, .auto)
        XCTAssertEqual(card.color, "teal")
        XCTAssertEqual(card.items.map(\.value), ["45К1234"])

        store.add(card)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        XCTAssertEqual(object?["version"] as? Int, 1)
        let written = try XCTUnwrap((object?["cards"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(written.keys), ["id", "title", "symbol", "color", "items", "createdAt", "updatedAt"],
                       "без подписи и с видом «Авто» ключи — как в версии 1")
    }

    func testSubtitleAndStyleSurviveRestart() throws {
        let store = FactStore(rootURL: root)
        var card = kamila(updatedAt: Date(timeIntervalSince1970: 1_234_567.891))
        card.subtitle = "Подруга, 2-й подъезд"
        card.style = .hero
        store.add(card)

        let reopened = FactStore(rootURL: root)
        XCTAssertEqual(reopened.cards, [card], "подпись и вид должны пережить перезапуск")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any]
        let written = try XCTUnwrap((object?["cards"] as? [[String: Any]])?.first)
        XCTAssertEqual(written["subtitle"] as? String, "Подруга, 2-й подъезд")
        XCTAssertEqual(written["style"] as? String, "hero")
    }

    /// Вид не из списка, вид-число и подпись-число — от агента или будущей
    /// версии — не отправляют файл в «испорченные»: карточки читаются,
    /// незнакомое становится «Авто» и пустой подписью
    func testUnknownOrMistypedDesignFieldsDoNotBreakTheFile() throws {
        let json = """
        {"version": 1, "cards": [
          {"title": "Машина", "style": "glass", "subtitle": "   ", "items": [{"kind": "text", "label": "Госномер", "value": "А123ВС 777"}]},
          {"title": "Дача", "style": 3, "subtitle": 12, "items": [{"kind": "wifi", "label": "Wi-Fi", "value": "dacha-2024"}]}
        ]}
        """
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: fileURL)

        let cards = FactStore(rootURL: root).cards
        XCTAssertEqual(Set(cards.map(\.title)), ["Машина", "Дача"])
        XCTAssertEqual(cards.map(\.style), [.auto, .auto])
        XCTAssertEqual(cards.compactMap(\.subtitle), [])
        let names = try fm.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("facts.damaged-") }, "файл не должен считаться испорченным: \(names)")
    }

    func testInitKeepsOldCallsAndCleansSubtitle() {
        // Вызов из прежних версий — без подписи и вида
        let old = FactCard(title: "Дом Камилы", symbol: "house.fill", color: "teal", items: [],
                           createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
        XCTAssertNil(old.subtitle)
        XCTAssertEqual(old.style, .auto)
        XCTAssertNil(FactCard(title: "Дача", subtitle: "  \n ", items: []).subtitle, "пустая подпись — её нет")
        XCTAssertEqual(FactCard(title: "Дача", subtitle: " Загородный дом ", items: []).subtitle, "Загородный дом")
        // «Скопировать всё» и «Поделиться» берут подпись второй строкой
        let dacha = FactCard(title: "Дача", subtitle: "Загородный дом", items: [FactItem(kind: .wifi, label: "Wi-Fi", value: "dacha-2024")])
        XCTAssertEqual(dacha.plainText, "Дача\nЗагородный дом\nWi-Fi: dacha-2024")
    }

    // MARK: - Вид по содержимому

    func testAutomaticStyleFollowsContent() {
        // Код домофона и короткие поля — «Акцент»
        XCTAssertEqual(kamila().resolvedStyle, .hero)
        // Текст абзацами — «Заметка»
        let nanny = FactCard(title: "Памятка для няни", items: [
            FactItem(kind: .note, label: "Заметка", value: "Аллергия на орехи и киви. В аптечке на кухне — супрастин."),
            FactItem(kind: .note, label: "Режим", value: "Обед в 13:00, сон с 13:30 до 15:30. Перед сном — книжка, ночник не выключать."),
            FactItem(kind: .phone, label: "Мама", value: "+7 916 765-43-21"),
        ])
        XCTAssertEqual(nanny.resolvedStyle, .note)
        // Короткие поля без кода — «Компакт»; длинное значение остаётся строкой
        let car = FactCard(title: "Машина", items: [
            FactItem(kind: .text, label: "Госномер", value: "А123ВС 777"),
            FactItem(kind: .text, label: "Парковка", value: "−2 этаж, место 114"),
            FactItem(kind: .date, label: "ОСАГО до", value: "14 марта 2027"),
        ])
        XCTAssertEqual(car.resolvedStyle, .compact)
        XCTAssertEqual(car.items.map(\.isCompactValue), [true, false, true])
        // Адрес, ссылка и телефон — «Минимал»
        let contacts = FactCard(title: "Сантехник", items: [
            FactItem(kind: .phone, label: "Телефон", value: "+7 916 000-00-00"),
            FactItem(kind: .address, label: "Мастерская", value: "Москва, Ленинский проспект, 30"),
            FactItem(kind: .link, label: "Сайт", value: "santehnik.example.com"),
        ])
        XCTAssertEqual(contacts.resolvedStyle, .minimal)
        // Пустые поля не считаются; без полей — «Минимал»
        XCTAssertEqual(FactCard(title: "Пусто", items: [FactItem(kind: .code, label: "Код", value: "  ")]).resolvedStyle, .minimal)
        // Выбранный вид важнее подбора
        var chosen = kamila()
        chosen.style = .minimal
        XCTAssertEqual(chosen.resolvedStyle, .minimal)
    }

    func testHeroItemIsTheValueYouType() {
        // У Wi-Fi крупно — пароль, а не имя сети
        let wifi = FactCard(title: "Wi-Fi", items: [
            FactItem(kind: .wifi, label: "Сеть", value: "Dacha-5G"),
            FactItem(kind: .wifi, label: "Пароль", value: "sunflower-2024"),
        ])
        XCTAssertEqual(wifi.heroItem?.label, "Пароль")
        XCTAssertEqual(kamila().heroItem?.label, "Домофон")
        // Явный «Акцент» без кода — первое короткое поле, а не адрес
        let office = FactCard(title: "Офис", style: .hero, items: [
            FactItem(kind: .address, label: "Адрес", value: "Пресненская наб., 12"),
            FactItem(kind: .number, label: "Пропуск", value: "7731"),
        ])
        XCTAssertEqual(office.heroItem?.label, "Пропуск")
    }

    // MARK: - Цвет по теме

    func testNewCardWithoutColorGetsThemeColor() {
        func color(_ title: String, _ items: [FactItem] = [], symbol: String = FactCard.defaultSymbol) -> String {
            FactCard(title: title, symbol: symbol, items: items).color
        }
        XCTAssertEqual(color("Дом Камилы"), "teal")
        XCTAssertEqual(color("Дача"), "green")
        XCTAssertEqual(color("Wi-Fi на даче"), "green", "дача важнее связи")
        XCTAssertEqual(color("Wi-Fi дома"), "blue", "связь важнее дома")
        XCTAssertEqual(color("Машина"), "orange")
        XCTAssertEqual(color("Реквизиты ООО «Ромашка»"), "graphite")
        XCTAssertEqual(color("Логопед Николая"), "pink")
        XCTAssertEqual(color("День рождения Ольги"), "purple")
        XCTAssertEqual(color("Отель в Сочи"), "indigo")
        // Название ничего не говорит — по подписям полей, по значку, по видам
        XCTAssertEqual(color("Камила", [FactItem(kind: .code, label: "Домофон", value: "45")]), "teal")
        XCTAssertEqual(color("Сейф", [FactItem(kind: .code, label: "Комбинация", value: "1234")]), "orange")
        XCTAssertEqual(color("Камила", symbol: "heart.fill"), "pink")
        XCTAssertEqual(color("Покупки", symbol: "cart.fill"), FactCard.defaultColor, "тележка — не машина")
        XCTAssertEqual(color("Домодедово"), FactCard.defaultColor, "«Домодедово» — не дом")
        XCTAssertEqual(color("Любимые цвета"), FactCard.defaultColor)
        // Выбранный цвет не подменяется
        XCTAssertEqual(FactCard(title: "Дача", color: "pink", items: []).color, "pink")
        // Каждый подобранный цвет — из палитры
        let names = Set(Theme.palette.map(\.name))
        XCTAssertTrue(FactSymbols.colorRules.allSatisfy { names.contains($0.color) })
    }

    // MARK: - Резервная копия

    /// facts.json лежит в Vault, поэтому копия берёт его сама. После
    /// восстановления уведомление перечитывает карточки
    func testEncryptedBackupRoundTripsFacts() throws {
        let vault = root.appendingPathComponent("Vault", isDirectory: true)
        let backups = root.appendingPathComponent("Backups", isDirectory: true)
        let key = Data((0..<32).map(UInt8.init))
        let engine = EncryptedBackupEngine()

        let store = FactStore(rootURL: vault)
        let card = kamila(updatedAt: Date(timeIntervalSince1970: 5_000))
        store.add(card)
        _ = try engine.createBackup(vaultURL: vault, backupRootURL: backups, keyData: key)

        // После копии карточку удалили — восстановление должно её вернуть
        store.delete(id: card.id)
        XCTAssertTrue(store.cards.isEmpty)

        _ = try engine.restoreLatest(backupRootURL: backups, vaultURL: vault, keyData: key)
        NotificationCenter.default.post(name: .vaultDidRestore, object: nil)

        XCTAssertEqual(store.cards, [card])
    }
}
