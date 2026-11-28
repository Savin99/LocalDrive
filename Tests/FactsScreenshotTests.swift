import SwiftUI
import XCTest
@testable import LocalDrive

// Снимки страницы «Карточки»: светлая и тёмная тема, редактор, экран
// карточки, пустое состояние, каждый вид карточки («Акцент», «Компакт»,
// «Заметка», «Минимал») и черновик в чате.
// ImageRenderer не рисует NavigationStack и ScrollView, поэтому экраны
// снимаются из настоящего окна (drawHierarchy), а сама карточка — ImageRenderer.
// PNG складываются в build/shots рядом с проектом. Тест ничего не сравнивает:
// он падает, только если снимок не получился — смотреть глазами
@MainActor
final class FactsScreenshotTests: XCTestCase {
    private var root: URL!
    private var windows: [UIWindow] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FactsShots-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        for window in windows { window.isHidden = true }
        windows = []
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var shotsURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/shots", isDirectory: true)
    }

    static let kamila = FactCard(
        title: "Дом Камилы",
        symbol: "house.fill",
        color: "teal",
        items: [
            FactItem(kind: .code, label: "Домофон", value: "45К1234"),
            FactItem(kind: .number, label: "Подъезд", value: "2"),
            FactItem(kind: .number, label: "Этаж", value: "3"),
            FactItem(kind: .number, label: "Квартира", value: "47"),
            FactItem(kind: .address, label: "Адрес", value: "Москва, Тверская 5"),
        ],
        createdAt: Date(timeIntervalSince1970: 1_790_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_790_000_000)
    )

    static let dacha = FactCard(
        title: "Дача",
        subtitle: "Загородный дом",
        symbol: "leaf.fill",
        color: "green",
        items: [
            FactItem(kind: .wifi, label: "Wi-Fi", value: "dacha-2024"),
            FactItem(kind: .text, label: "Ключи", value: "под крыльцом, слева"),
            FactItem(kind: .link, label: "Как доехать", value: "https://yandex.ru/maps/-/CHuR4Ky"),
            FactItem(kind: .phone, label: "Сторож", value: "+7 916 123-45-67"),
        ],
        createdAt: Date(timeIntervalSince1970: 1_780_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_780_000_000)
    )

    static let car = FactCard(
        title: "Машина",
        subtitle: "Kia Rio, белая",
        symbol: "car.fill",
        color: "orange",
        items: [
            FactItem(kind: .text, label: "Госномер", value: "А123ВС 777"),
            FactItem(kind: .text, label: "Парковка", value: "−2 этаж, место 114"),
            FactItem(kind: .date, label: "ОСАГО до", value: "14 марта 2027"),
        ],
        createdAt: Date(timeIntervalSince1970: 1_770_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_770_000_000)
    )

    /// Памятка: текст абзацами — «Авто» рисует её «Заметкой»
    static let nanny = FactCard(
        title: "Памятка для няни",
        subtitle: "Миша, 4 года",
        symbol: "figure.child",
        color: "purple",
        items: [
            FactItem(kind: .note, label: "Заметка", value: "Аллергия на орехи и киви. В аптечке на кухне — супрастин, половина таблетки."),
            FactItem(kind: .note, label: "Режим", value: "Обед в 13:00, сон с 13:30 до 15:30. Перед сном — книжка, ночник не выключать."),
            FactItem(kind: .phone, label: "Мама", value: "+7 916 765-43-21"),
        ],
        createdAt: Date(timeIntervalSince1970: 1_760_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_760_000_000)
    )

    /// Офис — вид выбран явно: «Компакт» даже с кодом пропуска
    static let office = FactCard(
        title: "Офис",
        subtitle: "Пресненская наб., 12",
        symbol: "briefcase.fill",
        color: "graphite",
        style: .compact,
        items: [
            FactItem(kind: .number, label: "Этаж", value: "42"),
            FactItem(kind: .text, label: "Переговорка", value: "Нева"),
            FactItem(kind: .code, label: "Пропуск", value: "7731"),
            FactItem(kind: .text, label: "Парковка", value: "B2, место 17"),
            FactItem(kind: .link, label: "Пропуск для гостя", value: "https://pass.example.com/guest"),
        ],
        createdAt: Date(timeIntervalSince1970: 1_750_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_750_000_000)
    )

    private func makeStore(cards: [FactCard]) -> FactStore {
        let store = FactStore(rootURL: root.appendingPathComponent(UUID().uuidString))
        cards.forEach(store.add)
        return store
    }

    private var store: FactStore { makeStore(cards: [Self.kamila, Self.dacha, Self.car, Self.nanny, Self.office]) }

    func testPageLight() throws {
        try shoot(FactsView().environment(store), style: .light, name: "facts-page-light")
    }

    func testPageDark() throws {
        try shoot(FactsView().environment(store), style: .dark, name: "facts-page-dark")
    }

    func testEmptyPage() throws {
        try shoot(FactsView().environment(makeStore(cards: [])), style: .light, name: "facts-empty-light")
    }

    func testEmptyPageDark() throws {
        try shoot(FactsView().environment(makeStore(cards: [])), style: .dark, name: "facts-empty-dark")
    }

    func testDetailLight() throws {
        let view = NavigationStack { FactDetailView(cardID: Self.kamila.id) }.environment(store)
        try shoot(view, style: .light, name: "facts-detail-light")
    }

    func testDetailDark() throws {
        let view = NavigationStack { FactDetailView(cardID: Self.kamila.id) }.environment(store)
        try shoot(view, style: .dark, name: "facts-detail-dark")
    }

    func testEditorLight() throws {
        try shoot(FactEditorView(card: Self.kamila) { _ in }.environment(store), style: .light, name: "facts-editor-light")
    }

    func testEditorDark() throws {
        try shoot(FactEditorView(card: Self.kamila) { _ in }.environment(store), style: .dark, name: "facts-editor-dark")
    }

    func testNewCardEditor() throws {
        try shoot(FactEditorView(card: nil) { _ in }.environment(makeStore(cards: [])), style: .light, name: "facts-editor-new-light")
    }

    /// Ответ чата «домофон Камилы»: подсвечено одно поле. Карточка без
    /// навигации, поэтому её рисует ImageRenderer
    func testHighlightedCard() throws {
        let intercom = Self.kamila.items[0].id
        try render(FactCardView(card: Self.kamila, highlighted: [intercom]), name: "fact-card-highlight")
        // «Где живёт Камила» — подсвечен адрес, строка под «Акцентом»
        let address = Self.kamila.items[4].id
        try render(FactCardView(card: Self.kamila, highlighted: [address]), name: "fact-card-highlight-address")
    }

    // MARK: - Виды карточки

    /// Код домофона и короткие поля — «Авто» выбирает «Акцент»
    func testHeroStyle() throws {
        XCTAssertEqual(Self.kamila.resolvedStyle, .hero)
        try render(FactCardView(card: Self.kamila) {}, name: "fact-style-hero")
    }

    /// Госномер, парковка, ОСАГО — короткие поля, «Авто» выбирает «Компакт».
    /// Ниже — «Офис», где «Компакт» выбран явно, с длинной ссылкой строкой
    func testCompactStyle() throws {
        XCTAssertEqual(Self.car.resolvedStyle, .compact)
        let view = VStack(spacing: 12) {
            FactCardView(card: Self.car) {}
            FactCardView(card: Self.office) {}
        }
        try render(view, name: "fact-style-compact")
    }

    func testNoteStyle() throws {
        XCTAssertEqual(Self.nanny.resolvedStyle, .note)
        try render(FactCardView(card: Self.nanny) {}, name: "fact-style-note")
    }

    /// Дача явным «Минимал»: подписи над значениями, без «Акцента» у Wi-Fi
    func testMinimalStyle() throws {
        var dacha = Self.dacha
        dacha.style = .minimal
        try render(FactCardView(card: dacha) {}, name: "fact-style-minimal")
    }

    /// Крайние случаи: пароль в 30 знаков, название в две строки, шесть
    /// коротких полей под «Акцентом», нечётная сетка «Компакта» с длинной подписью
    func testEdgeCases() throws {
        let longPassword = FactCard(
            title: "Wi-Fi в офисе на Пресненской набережной, переговорные",
            subtitle: "Гостевая сеть для клиентов и подрядчиков, третий этаж",
            symbol: "wifi",
            items: [
                FactItem(kind: .wifi, label: "Пароль", value: "Kv9!xT-27_long-password-2026ZZ"),
                FactItem(kind: .wifi, label: "Сеть", value: "Office-Guest"),
            ]
        )
        let manyChips = FactCard(
            title: "Логопед Николая",
            symbol: "figure.child",
            items: [
                FactItem(kind: .code, label: "Домофон", value: "19#7088"),
                FactItem(kind: .number, label: "Подъезд", value: "1"),
                FactItem(kind: .number, label: "Этаж", value: "4"),
                FactItem(kind: .number, label: "Квартира", value: "19"),
                FactItem(kind: .number, label: "Кабинет", value: "3"),
                FactItem(kind: .number, label: "Минут", value: "30"),
                FactItem(kind: .text, label: "Длительность занятия, минут", value: "30"),
                FactItem(kind: .address, label: "Адрес", value: "Москва, проспект Маршала Жукова, 28, корпус 2"),
            ]
        )
        let oddGrid = FactCard(
            title: "Размеры детей",
            symbol: "person.2.fill",
            items: [
                FactItem(kind: .text, label: "Обувь Николая (зимняя)", value: "31"),
                FactItem(kind: .text, label: "Куртка", value: "128–134"),
                FactItem(kind: .text, label: "Шапка", value: "54"),
            ]
        )
        XCTAssertEqual(longPassword.resolvedStyle, .hero)
        XCTAssertEqual(manyChips.resolvedStyle, .hero)
        XCTAssertEqual(oddGrid.resolvedStyle, .compact)
        let view = VStack(spacing: 12) {
            FactCardView(card: longPassword) {}
            FactCardView(card: manyChips) {}
            FactCardView(card: oddGrid) {}
        }
        try render(view, name: "fact-edge-cases")
    }

    /// Черновик в чате: несохранённый — «Сохранить» и «Изменить», сохранённый —
    /// тихая отметка
    func testProposalInChat() throws {
        let draft = FactCard(
            title: "Wi-Fi на даче",
            subtitle: "Роутер в прихожей",
            symbol: "wifi",
            items: [
                FactItem(kind: .wifi, label: "Сеть", value: "Dacha-5G"),
                FactItem(kind: .wifi, label: "Пароль", value: "sunflower-2024"),
            ]
        )
        XCTAssertEqual(draft.color, "green", "«на даче» — зелёная, а не индиго по умолчанию")
        let saved = makeStore(cards: [Self.car])
        let view = VStack(spacing: 24) {
            FactProposalCardView(draft: draft).environment(makeStore(cards: []))
            FactProposalCardView(draft: Self.car).environment(saved)
        }
        try render(view, name: "fact-proposal")
    }

    /// Карточка без окна: светлая и тёмная тема, ширина iPhone 18 Pro
    private func render<V: View>(_ view: V, name: String) throws {
        try FileManager.default.createDirectory(at: shotsURL, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let content = view
                .padding(16)
                .frame(width: 402)
                .background(Theme.background)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage, "ImageRenderer не нарисовал \(name)")
            let file = "\(name)-\(scheme == .dark ? "dark" : "light").png"
            try XCTUnwrap(image.pngData()).write(to: shotsURL.appendingPathComponent(file))
        }
    }

    /// Окно поверх приложения-хозяина в размер экрана: так видны шапка,
    /// поиск и безопасные области, как на iPhone
    private func shoot<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String) throws {
        try FileManager.default.createDirectory(at: shotsURL, withIntermediateDirectories: true)
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "Нет сцены приложения-хозяина"
        )
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.tint(Theme.ink))
        window.makeKeyAndVisible()
        // Окно живёт до конца теста: снятое с экрана посреди ожидания роняло
        // асинхронный тест ошибкой SwiftUI «InvalidTransition»
        windows.append(window)

        // Дать SwiftUI разложить экран и доиграть появление
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 10_000, "Снимок \(name) пустой")
        try data.write(to: shotsURL.appendingPathComponent("\(name).png"))
    }
}
