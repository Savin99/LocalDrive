import XCTest
@testable import LocalDrive

// Карточки-факты в чате: «запомни …» без облака и ответы «дом Камилы»,
// «домофон Камилы», «где живёт Камила». Владелец 24.10.2026: «что я прошу
// запомнить и чего нет в документах — и чтобы быстро спросить»
@MainActor
final class FactChatTests: XCTestCase {
    private var root: URL!
    private var store: VaultStore!
    private var search: SearchService!
    private var facts: FactStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalDriveFactChat-\(UUID().uuidString)", isDirectory: true)
        store = VaultStore(rootURL: root)
        search = SearchService(store: store, databaseURL: nil)
        facts = FactStore(rootURL: root)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        facts = nil
        search = nil
        store = nil
        root = nil
    }

    // MARK: - Разбор «запомни»

    func testRememberHomeBecomesHomeCard() throws {
        let card = try XCTUnwrap(FactDraftParser.draft(from: "запомни: у Камилы домофон 45К, этаж 3, адрес Москва Тверская 5, кв 12"))
        XCTAssertEqual(card.title, "Дом Камилы")
        XCTAssertEqual(card.symbol, "house.fill")
        XCTAssertEqual(card.items.map(\.label), ["Домофон", "Этаж", "Адрес", "Квартира"])
        XCTAssertEqual(card.items.map(\.value), ["45К", "3", "Москва Тверская 5", "12"])
        XCTAssertEqual(card.items.first { $0.label == "Адрес" }?.kind, .address)
        XCTAssertEqual(card.items.first { $0.label == "Домофон" }?.kind, .code)
    }

    func testRememberWithTitleAndMixedValues() throws {
        let card = try XCTUnwrap(FactDraftParser.draft(from: "Запиши Дача — код калитки 2580; wifi Dacha2024, сайт https://snt-rassvet.ru, телефон председателя +7 916 123-45-67"))
        XCTAssertEqual(card.title, "Дача")
        XCTAssertEqual(card.items.first { $0.kind == .link }?.value, "https://snt-rassvet.ru")
        XCTAssertEqual(card.items.first { $0.kind == .phone }?.value, "+7 916 123-45-67")
        XCTAssertEqual(card.items.first { $0.label == "Калитка" }?.value, "2580")
        XCTAssertEqual(card.items.first { $0.kind == .wifi }?.value, "Dacha2024")
    }

    func testNotARememberRequest() {
        XCTAssertNil(FactDraftParser.draft(from: "я запомнил домофон"))
        XCTAssertNil(FactDraftParser.draft(from: "дом Камилы"))
        XCTAssertNil(FactDraftParser.draft(from: "запомни"))
    }

    func testFemaleGenitiveBecomesNominative() {
        XCTAssertEqual(FactDraftParser.nominative("Камилы"), "Камила")
        XCTAssertEqual(FactDraftParser.nominative("Ольги"), "Ольга")
        XCTAssertEqual(FactDraftParser.nominative("Марии"), "Мария")
    }

    // MARK: - Ответы карточками

    private func kamila() -> FactCard {
        FactCard(title: "Дом Камилы", symbol: "house.fill", items: [
            FactItem(kind: .address, label: "Адрес", value: "Москва, Тверская 5"),
            FactItem(kind: .code, label: "Домофон", value: "45К"),
            FactItem(kind: .text, label: "Этаж", value: "3"),
        ])
    }

    private func reply(_ text: String) async -> ChatReply {
        var router = ChatRouter(search: search)
        router.facts = facts
        return await router.reply(to: text).0
    }

    private func shown(_ answer: ChatReply) -> (UUID, [UUID])? {
        guard case .fact(let id, let items) = answer.cards.first else { return nil }
        return (id, items)
    }

    func testHomeQuestionShowsCard() async {
        let card = kamila()
        facts.add(card)
        let answer = await reply("дом Камилы")
        XCTAssertEqual(shown(answer)?.0, card.id)
        XCTAssertTrue(answer.isConfident)
    }

    func testFieldQuestionHighlightsField() async throws {
        let card = kamila()
        facts.add(card)
        let intercom = try XCTUnwrap(card.items.first { $0.label == "Домофон" })
        let answer = await reply("код домофона Камилы")
        XCTAssertEqual(shown(answer)?.0, card.id)
        XCTAssertEqual(shown(answer)?.1, [intercom.id])
    }

    func testWhereLivesShowsAddressFromCard() async throws {
        let card = kamila()
        facts.add(card)
        let address = try XCTUnwrap(card.items.first { $0.kind == .address })
        let answer = await reply("где живёт Камила")
        XCTAssertEqual(shown(answer)?.0, card.id, "ответ не карточкой: \(answer.text)")
        XCTAssertTrue(shown(answer)?.1.contains(address.id) == true)
    }

    func testNameAloneFindsCardWhenNoDocuments() async {
        let card = kamila()
        facts.add(card)
        let answer = await reply("Камила")
        XCTAssertEqual(shown(answer)?.0, card.id)
    }

    func testUnknownNameIsNotAnotherHome() async {
        facts.add(kamila())
        let answer = await reply("дом Петра")
        XCTAssertNil(shown(answer), "«дом Петра» показал чужой дом")
    }

    /// Карточки владельца: в них есть поля-числа и адреса, но не дни рождения
    private func ownersCards() -> [FactCard] {
        [
            FactCard(title: "Логопед Николая", symbol: "figure.child", items: [
                FactItem(kind: .address, label: "Адрес", value: "Москва, проспект Маршала Жукова, 28"),
                FactItem(kind: .number, label: "Подъезд", value: "1"),
                FactItem(kind: .number, label: "Квартира", value: "19"),
                FactItem(kind: .code, label: "Домофон", value: "19#7088"),
                FactItem(kind: .number, label: "Длительность занятия, минут", value: "30"),
                FactItem(kind: .link, label: "Открыть в Яндекс.Картах", value: "yandex.ru/maps?text=55.776072,37.475585"),
            ]),
            FactCard(title: "Квартира Камиллы", symbol: "house.fill", items: [
                FactItem(kind: .number, label: "Квартира", value: "178"),
                FactItem(kind: .number, label: "Этаж", value: "8"),
            ]),
        ]
    }

    /// Иванова Анна Сергеевна, родилась 12.05.1985 — вектор ChatFieldFixTests
    private static let ivanovaRussian = """
    ПАСПОРТ
    PNRUSIVANOVA<<ANNA<SERGEEVNA<<<<<<<<<<<<<<<<
    4516543213RUS8505121F<<<<<<<0120315690001<44
    """

    /// Владелец 26.10.2026: «Какого числа у ольги день рождение» — показались
    /// «Логопед Николая» и «Квартира Камиллы»: «числа» нашлось видом поля
    /// «число», «день» — видом «дата». Вопрос о человеке из документов —
    /// ответ его паспортом
    func testBirthdayQuestionIsNotAnsweredByCardsWithNumbers() async throws {
        ownersCards().forEach(facts.add)
        store.createFolder(name: "Паспорта", icon: "folder.fill", color: "indigo")
        let folder = try XCTUnwrap(store.folders.last)
        store.importData(Data(Self.ivanovaRussian.utf8), preferredName: "иванова.txt", to: folder)
        search.reconcile()
        await search.waitUntilIdle()
        let passports = await search.documents(ofTypes: [.passportRU])
        let passport = try XCTUnwrap(passports.first)

        for question in ["Какого числа у анны день рождение", "какого числа у Анны день рождения", "когда день рождения у Анны"] {
            let answer = await reply(question)
            XCTAssertNil(shown(answer), "«\(question)» — ответ карточками: \(answer.text)")
            XCTAssertEqual(answer.cards.first, .fields(documentID: passport.id, keys: [FieldKey.birthDate]), "«\(question)»: \(answer.text)")
        }
        // Слова-понятия сами по себе карточку не выбирают
        XCTAssertTrue(FactSearch.matches("какого числа день", in: facts.cards).isEmpty)
        // А вопрос о карточке — по-прежнему карточкой
        let floor = await reply("какой этаж у Камиллы")
        XCTAssertEqual(shown(floor)?.0, facts.cards.first { $0.title == "Квартира Камиллы" }?.id, floor.text)
    }

    /// «Запомни» о том, у кого карточка уже есть, — черновик, а не ответ ею
    func testRememberAboutKnownPersonIsNotALookup() async throws {
        ownersCards().forEach(facts.add)
        let session = ChatSession(search: search)
        session.useFacts(facts)
        session.send("запомни: у Камиллы домофон 45К1234, этаж 8")
        for _ in 0..<300 where session.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
        let answer = try XCTUnwrap(session.messages.last)
        guard case .factProposal = answer.cards.first?.content else { return XCTFail("не черновик: \(answer.text)") }
    }

    // MARK: - Облако: оформление карточки агентом

    /// Агент может задать подпись, цвет палитры, вид и значки; в строгой
    /// схеме OpenAI необязательный enum оборачивается в anyOf: [enumSchema, null]
    /// (иначе сервер отклоняет null, которого нет в списке enum)
    func testProposeSchemaOffersDesignAsStrictEnums() throws {
        let propose = try XCTUnwrap(CloudChatFactTools.tools.first { $0["name"]?.string == "propose_fact_card" })
        let properties = try XCTUnwrap(propose["parameters"]?["properties"]?.object)
        XCTAssertEqual(Set(properties.keys), ["id", "title", "subtitle", "symbol", "color", "style", "items"])
        XCTAssertEqual(properties["color"]?["enum"]?.array?.compactMap(\.string), Theme.palette.map(\.name))
        XCTAssertEqual(properties["style"]?["enum"]?.array?.compactMap(\.string), ["auto", "minimal", "hero", "compact", "note"])
        XCTAssertEqual(Set(properties["items"]?["items"]?["properties"]?.object?.keys.map { $0 } ?? []), ["kind", "label", "value", "symbol"])

        let strict = try XCTUnwrap(OpenAIChatDialect.tools.array?.first { $0["name"]?.string == "propose_fact_card" }?["parameters"])
        XCTAssertEqual(strict["additionalProperties"]?.bool, false)
        XCTAssertEqual(Set(strict["required"]?.array?.compactMap(\.string) ?? []), Set(properties.keys))
        XCTAssertEqual(strict["properties"]?["title"]?["type"], "string", "обязательное — без null")

        let colorBranches = try XCTUnwrap(strict["properties"]?["color"]?["anyOf"]?.array)
        XCTAssertEqual(colorBranches.count, 2)
        XCTAssertEqual(colorBranches.first?["type"], "string")
        XCTAssertEqual(colorBranches.first?["enum"], properties["color"]?["enum"])
        XCTAssertEqual(colorBranches.last?["type"], "null")

        let styleBranches = try XCTUnwrap(strict["properties"]?["style"]?["anyOf"]?.array)
        XCTAssertEqual(styleBranches.count, 2)
        XCTAssertEqual(styleBranches.first?["type"], "string")
        XCTAssertEqual(styleBranches.first?["enum"], properties["style"]?["enum"])
        XCTAssertEqual(styleBranches.last?["type"], "null")

        XCTAssertEqual(strict["properties"]?["subtitle"]?["type"], ["string", "null"])

        let find = try XCTUnwrap(OpenAIChatDialect.tools.array?.first { $0["name"]?.string == "find_fact_cards" }?["parameters"])
        XCTAssertEqual(find["properties"]?["offset"]?["type"], ["integer", "null"])
    }

    func testDraftTakesSubtitleColorStyleAndSymbols() throws {
        let arguments: CloudJSON = [
            "title": "Машина", "subtitle": " Kia Rio, белая ", "symbol": "car.fill", "color": "orange", "style": "hero",
            "items": [
                ["kind": "text", "label": "Госномер", "value": "А123ВС 777", "symbol": "car.side.fill"],
                ["kind": "date", "label": "ОСАГО до", "value": "14 марта 2027", "symbol": .null],
            ],
        ]
        let card = try XCTUnwrap(CloudChatFactTools.draft(from: arguments, facts: facts))
        XCTAssertEqual(card.subtitle, "Kia Rio, белая")
        XCTAssertEqual(card.symbol, "car.fill")
        XCTAssertEqual(card.color, "orange")
        XCTAssertEqual(card.style, .hero)
        XCTAssertEqual(card.items.map(\.symbol), ["car.side.fill", nil])
    }

    /// Цвет не из палитры, выдуманные вид и значок, null строгой схемы —
    /// черновик не ломают: цвет по теме, «Авто», значок по полям
    func testDraftReplacesUnknownDesignWithThemeDefaults() throws {
        let items: CloudJSON = [["kind": "wifi", "label": "Wi-Fi", "value": "dacha-2024"]]
        let invented: CloudJSON = ["title": "Дача", "subtitle": "  ", "symbol": "no.such.symbol", "color": "neon", "style": "glass", "items": items]
        let nulls: CloudJSON = ["title": "Дача", "subtitle": .null, "symbol": .null, "color": .null, "style": .null, "items": items]
        for arguments in [invented, nulls] {
            let card = try XCTUnwrap(CloudChatFactTools.draft(from: arguments, facts: facts))
            XCTAssertNil(card.subtitle)
            XCTAssertEqual(card.color, "green", "«Дача» — зелёная, а не индиго")
            XCTAssertEqual(card.style, .auto)
            XCTAssertEqual(card.symbol, "wifi")
        }
    }

    /// Правка, которая не прислала оформление (null), его не теряет; то, что
    /// прислала, — заменяет
    func testEditKeepsDesignThatWasNotSent() throws {
        let card = FactCard(title: "Дом Камилы", subtitle: "Подруга", symbol: "house.fill", color: "pink", style: .compact, items: [
            FactItem(kind: .code, label: "Домофон", value: "45К"),
        ])
        facts.add(card)
        let id = CloudJSON.string(CloudChatFactTools.encodeID(card.id))
        let items: CloudJSON = [["kind": "code", "label": "Домофон", "value": "99"], ["kind": "number", "label": "Этаж", "value": "3"]]

        let edit: CloudJSON = ["id": id, "title": "Дом Камилы", "subtitle": .null, "symbol": .null, "color": .null, "style": .null, "items": items]
        let kept = try XCTUnwrap(CloudChatFactTools.draft(from: edit, facts: facts))
        XCTAssertEqual(kept.id, card.id)
        XCTAssertEqual(kept.subtitle, "Подруга")
        XCTAssertEqual(kept.symbol, "house.fill", "значок не подменяется подбором по полям")
        XCTAssertEqual(kept.color, "pink")
        XCTAssertEqual(kept.style, .compact)
        XCTAssertEqual(kept.items.map(\.value), ["99", "3"])

        let restyle: CloudJSON = ["id": id, "title": "Дом Камилы", "subtitle": "Москва, Тверская 5", "symbol": "building.2.fill",
                                  "color": "teal", "style": "hero", "items": items]
        let changed = try XCTUnwrap(CloudChatFactTools.draft(from: restyle, facts: facts))
        XCTAssertEqual(changed.subtitle, "Москва, Тверская 5")
        XCTAssertEqual(changed.symbol, "building.2.fill")
        XCTAssertEqual(changed.color, "teal")
        XCTAssertEqual(changed.style, .hero)
    }

    func testProposeToolShowsStyledDraftWithoutSaving() throws {
        var cards: [ChatCard] = []
        let result = CloudChatFactTools.run("propose_fact_card", arguments: [
            "title": "Памятка для няни", "style": "note", "color": "purple",
            "items": [["kind": "note", "label": "Заметка", "value": "Аллергия на орехи"]],
        ], facts: facts, cards: &cards)
        XCTAssertNotNil(result["proposed"]?.string)
        guard case .factProposal(let draft) = cards.first else { return XCTFail("нет черновика: \(result)") }
        XCTAssertEqual(draft.style, .note)
        XCTAssertEqual(draft.color, "purple")
        XCTAssertTrue(facts.cards.isEmpty, "черновик сохранился без «Сохранить»")
    }

    // MARK: - Облако: поиск и опись с честным покрытием

    private func addNumberedCards(_ count: Int, from start: Int = 0) {
        for index in start..<(start + count) {
            let date = Date(timeIntervalSince1970: Double(1_000 + index))
            facts.add(FactCard(title: "Карточка \(index)", subtitle: index == 0 ? "Первая" : nil, symbol: "house.fill",
                               color: "teal", style: .hero, items: [FactItem(kind: .code, label: "Код", value: "\(index)")],
                               createdAt: date, updatedAt: date))
        }
    }

    func testFindFactCardsPagesWithHonestCoverage() throws {
        addNumberedCards(25)
        var cards: [ChatCard] = []

        let first = CloudChatFactTools.run("find_fact_cards", arguments: ["query": "", "offset": .null], facts: facts, cards: &cards)
        XCTAssertEqual(first["total"]?.int, 25)
        XCTAssertEqual(first["shown"]?.int, 20)
        XCTAssertEqual(first["has_more"]?.bool, true)
        XCTAssertEqual(first["next_offset"]?.int, 20)
        XCTAssertEqual(first["cards"]?.array?.count, 20)
        // Карточка описана вместе с оформлением: правка не потеряет его
        let newest = try XCTUnwrap(first["cards"]?.array?.first)
        XCTAssertEqual(newest["title"]?.string, "Карточка 24")
        XCTAssertEqual(newest["color"]?.string, "teal")
        XCTAssertEqual(newest["style"]?.string, "hero")
        XCTAssertEqual(newest["symbol"]?.string, "house.fill")
        XCTAssertNil(newest["subtitle"], "без подписи — без ключа")

        let second = CloudChatFactTools.run("find_fact_cards", arguments: ["query": "", "offset": 20], facts: facts, cards: &cards)
        XCTAssertEqual(second["shown"]?.int, 5)
        XCTAssertEqual(second["has_more"]?.bool, false)
        XCTAssertNil(second["next_offset"])
        XCTAssertEqual(second["cards"]?.array?.last?["subtitle"]?.string, "Первая")

        let beyond = CloudChatFactTools.run("find_fact_cards", arguments: ["query": "", "offset": 500], facts: facts, cards: &cards)
        XCTAssertEqual(beyond["shown"]?.int, 0)
        XCTAssertEqual(beyond["has_more"]?.bool, false)
        XCTAssertTrue(cards.isEmpty, "поиск ничего не показывает сам")
    }

    func testIndexReportsCardsBeyondHundred() {
        addNumberedCards(100)
        let full = CloudChatFactTools.index(facts).components(separatedBy: "\n")
        XCTAssertEqual(full.count, 100, "ровно сотня — без строки покрытия")

        addNumberedCards(5, from: 100)
        let lines = CloudChatFactTools.index(facts).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 101)
        XCTAssertEqual(lines.last, "… и ещё 5 карточек (используй find_fact_cards)")
        XCTAssertTrue(lines[0].hasSuffix("· Карточка 104 · Код"), lines[0])
    }

    func testRememberInChatProposesCardAndSaves() async throws {
        let session = ChatSession(search: search)
        session.useFacts(facts)
        session.send("запомни: у Камилы домофон 45К, этаж 3")
        for _ in 0..<300 where session.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
        let answer = try XCTUnwrap(session.messages.last)
        guard case .factProposal(let draft) = answer.cards.first?.content else { return XCTFail("нет черновика: \(answer.text)") }
        XCTAssertEqual(draft.title, "Дом Камилы")
        XCTAssertTrue(facts.cards.isEmpty, "карточка сохранилась без «Сохранить»")
    }
}
