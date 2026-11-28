import CryptoKit
import Foundation
import OSLog

// Облачный чат (docs/cloud-chat.md): OpenAI по умолчанию, Google Gemini — на выбор.
// Модель ведёт разговор и сама зовёт инструменты на iPhone: ищет и читает документы,
// смотрит папки и сканы, показывает карточки и (при необходимости) подгружает
// нативный GenUI-скилл (`load_ui_skill` → `render_ui`). Значения в карточках
// подставляет база; серию, номер и код подразделения модель не видит.
// История — только в памяти: на диск не пишется ничего; у OpenAI `store: false`
// отключает хранение состояния Responses API (не равно ZDR само по себе — см. docs/cloud-chat.md).

/// Какая модель отвечает в чате
enum CloudChatModel: String, CaseIterable, Sendable {
    case luna = "gpt-6-luna"
    case terra = "gpt-6.1-terra"
    case sol = "gpt-6.2-sol"
    case astra = "gpt-6.2-astra"
    case flash = "gemini-3.8-flash"
    case flashLite = "gemini-3.5-flash-lite"
    /// Без облака: правила и модель на iPhone
    case local

    var provider: CloudProvider? {
        switch self {
        case .luna, .terra, .sol, .astra: .openAI
        case .flash, .flashLite: .gemini
        case .local: nil
        }
    }

    var title: String {
        switch self {
        case .luna: "GPT-6 Luna — быстрая"
        case .terra: "GPT-6.1 Terra — зрение и живой текст"
        case .sol: "GPT-6.2 Sol — повседневный агент"
        case .astra: "GPT-6.2 Astra — самая умная, дорогая"
        case .flash: "Gemini 3.8 Flash"
        case .flashLite: "Gemini 3.5 Flash-Lite"
        case .local: "На iPhone"
        }
    }

    /// Подпись на чипе — коротко, чтобы поле ввода осталось в одну строку
    var chip: String {
        switch self {
        case .luna: "Luna"
        case .terra: "Terra"
        case .sol: "Sol"
        case .astra: "Astra"
        case .flash: "Flash"
        case .flashLite: "Lite"
        case .local: "iPhone"
        }
    }

    /// Что предложить на поле ввода: модели выбранного сервиса. «iPhone» не
    /// выбирают — чат только облачный (владелец 19.11.2026); без ключа и
    /// связи отвечают правила на iPhone сами
    static func choices(for provider: CloudProvider) -> [CloudChatModel] {
        allCases.filter { $0.provider == provider }
    }

    /// Luna — самая быстрая и дешёвая из GPT-6 ($0.1/$0.5 за миллион токенов)
    static func defaultModel(for provider: CloudProvider) -> CloudChatModel {
        switch provider {
        case .openAI: .luna
        case .gemini: .flash
        }
    }
}

/// Сколько модели думать
enum CloudChatReasoning: String, CaseIterable, Sendable {
    case auto
    case fast
    case deep

    var title: String {
        switch self {
        case .auto: "Авто"
        case .fast: "Быстро"
        case .deep: "Подумать"
        }
    }

    var chip: String {
        switch self {
        case .auto: "Авто"
        case .fast: "Быстро"
        case .deep: "Думать"
        }
    }

    /// Уровень рассуждения по актуальной документации OpenAI/Gemini (28.11.2026):
    /// - GPT-6 Luna и GPT-6.1 Terra: `none` … `max`.
    /// - GPT-6.2 Sol и GPT-6.2 Astra: `low` … `max` (`none` не поддерживается).
    /// - Gemini 3.8 Flash: `low`, `medium`, `high`; 3.5 Flash-Lite: `minimal` … `high`.
    func level(for model: CloudChatModel, message: String = "", hasAttachments: Bool = false, interface: Bool = false) -> String {
        let complex = Self.isComplex(message) || hasAttachments || (interface && Self.wantsInterface(message))
        switch (self, model) {
        case (.deep, _): return "high"
        case (.auto, .luna), (.auto, .terra): return complex ? "low" : "none"
        case (.fast, .luna), (.fast, .terra): return "none"
        case (.fast, .flashLite): return "minimal"
        case (.fast, _): return "low"
        case (.auto, _): return complex ? "medium" : "low"
        }
    }

    /// Вопрос, где вероятнее нужен график, сводка, калькулятор или форма
    static func wantsInterface(_ message: String) -> Bool {
        let lower = message.lowercased()
        let stems = ["сколько", "категор", "график", "диаграм", "таблиц", "сводк", "обзор", "что с мо", "подбер", "подобр",
                     "какие документы", "калькул", "ипотек", "кредит", "вклад", "платёж", "платеж", "бюджет", "поездк"]
        return stems.contains { lower.contains($0) }
    }

    /// Сложный вопрос: длинный или требующий анализа, сверки, расчёта, заполнения бланка или разбора
    static func isComplex(_ message: String) -> Bool {
        let lower = message.lowercased()
        if lower.count > 160 { return true }
        let stems = ["сравн", "посчита", "подсчит", "вычисл", "анализ", "проанализ", "сортир", "рассортир",
                     "разбер", "разлож", "распредел", "спланир", "объясн", "почему", "итог",
                     "заполн", "прочита", "посмотр", "бланк", "заявлен", "провер", "подготов", "состав", "вложен", "перевед"]
        return stems.contains { lower.contains($0) }
    }
}

/// Вложение, которое человек кинул в чат: id «a1», имя, кадры страниц JPEG,
/// извлечённый текст (PDF/TXT/локальный OCR) и при наличии нативный офисный файл (`input_file`).
struct CloudChatAttachment: Sendable, Equatable {
    let id: String
    let name: String
    let pages: [Data]
    let totalPages: Int
    let extractedText: String?
    let textTruncated: Bool
    let totalTextChars: Int
    let rawFile: ChatAttachmentInbox.RawFilePayload?
    let localOCRText: String?

    var jpeg: Data { pages.first ?? Data() }

    init(id: String, name: String, jpeg: Data) {
        self.id = id
        self.name = name
        self.pages = jpeg.isEmpty ? [] : [jpeg]
        self.totalPages = 1
        self.extractedText = nil
        self.textTruncated = false
        self.totalTextChars = 0
        self.rawFile = nil
        self.localOCRText = nil
    }

    init(
        id: String,
        name: String,
        pages: [Data],
        totalPages: Int = 1,
        extractedText: String? = nil,
        textTruncated: Bool = false,
        totalTextChars: Int = 0,
        rawFile: ChatAttachmentInbox.RawFilePayload? = nil,
        localOCRText: String? = nil
    ) {
        self.id = id
        self.name = name
        self.pages = pages
        self.totalPages = max(totalPages, max(1, pages.count))
        self.extractedText = extractedText
        self.textTruncated = textTruncated
        self.totalTextChars = max(totalTextChars, extractedText?.count ?? 0)
        self.rawFile = rawFile
        self.localOCRText = localOCRText
    }
}

/// Что видно, пока модель отвечает
enum CloudChatEvent: Sendable, Equatable {
    /// Итог рассуждения целиком, уже с маской номеров
    case thoughts(String)
    /// Текст ответа целиком, уже с маской номеров
    case text(String)
    /// Модель зовёт инструмент — новый раунд ответа
    case tool(String)
    /// Начало новой генерации ассистента (например после nudge) — сброс потокового GenUI-парсера
    case newResponse
    /// Что инструмент делает — шаг для экрана: «Ищу в документах: прописка»
    case step(ChatStep.Kind, String)
    /// Карточки show_cards / propose_* — показать сразу, до текста
    case cards([ChatCard])
    /// Готовый нативный GenUI-виджет от инструмента `render_ui`
    case genUI(GenUIDocument)
    /// Предложение запомнить владельца хранилища (`propose_set_owner`)
    case ownerSuggestion(OwnerSuggestion)
    /// Ответ интерфейсом в режиме строгого JSON-конверта: очередной кусок JSON без маски
    case answerDelta(String)
}

struct CloudChatReply: Sendable, Equatable {
    var text: String
    var cards: [ChatCard]
    var thoughts: String
    var thinkingSeconds: Double?
    var genUI: GenUIDocument? = nil
    var ownerSuggestion: OwnerSuggestion? = nil
    var sources: [Int64] = []
    var isRefusal: Bool = false
    var incompleteReason: String? = nil
}

/// Действия с файлами: модель предлагает, человек подтверждает на карточке.
/// Получает аргументы propose_file_actions в JSON и возвращает карточку.
/// Реализует агент B (FileProposalBuilder в Sources/Chat/Files/FileProposal.swift)
typealias FileProposalMaker = @MainActor (Data) throws -> ChatCard

@MainActor
final class CloudChatEngine {
    struct Configuration: Equatable, Sendable {
        var provider: CloudProvider
        var baseURL: String
        var apiKey: String
        var model: CloudChatModel
        var reasoning: CloudChatReasoning
    }

    static let maxRounds = 12
    /// Ни один инструмент не обрывает ход принудительно: даже после `show_cards`,
    /// `render_ui` и `propose_*` агент получает результат и сам решает, что сказать человеку.
    static let terminalTools: Set<String> = []

    /// Этап дольше этого — строкой в ленте шагов: где ушло время
    static let slowStage: TimeInterval = 3
    /// Сколько раз повторять временные 429/5xx до первого байта вывода
    static let maxTransientRetries = 2

    static let emptyAnswerNudge = "Предыдущий ответ оказался пустым. Выполни запрос пользователя: вызови нужный инструмент или дай понятный текстовый ответ."

    static func isCyrillic(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    /// Структурная проверка пустого ответа (без проверки алфавита — «42», даты,
    /// e-mail и ответы на английском являются валидными непустыми ответами).
    static func isEmptyAnswer(_ answer: String, genUI: Bool) -> Bool {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if genUI, let json = try? JSONValue(parsing: trimmed), json["version"] != nil || json["blocks"] != nil {
            let text = json["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty && (json["blocks"]?.array ?? []).isEmpty
        }
        return false
    }

    /// Извлекает встроенные ссылки-источники `[[d12]]` / `[[d12, d15]]` из Markdown-ответа
    /// и очищает текст для показа пользователю.
    static func extractCitations(from text: String) -> (cleaned: String, ids: [Int64]) {
        guard let regex = try? NSRegularExpression(pattern: #"\[\[\s*(d\d+(?:[\s,]+d\d+)*)\s*\]\]"#) else {
            return (text, [])
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, []) }
        var ids: [Int64] = []
        var seen = Set<Int64>()
        for match in matches {
            let inner = ns.substring(with: match.range(at: 1))
            for token in inner.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
                if let id = ChatCard.decodeID(String(token)), seen.insert(id).inserted {
                    ids.append(id)
                }
            }
        }
        var cleaned = regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        cleaned = cleaned.replacingOccurrences(of: #"[ \t]+([.,;:!?])"#, with: "$1", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), ids)
    }

    /// Опись документов для системной инструкции: id, вид, название, владелец,
    /// папка — без номеров. Стабильный префикс запроса: на нём работает кэш
    var documentIndex = ""
    /// Папки для облака: id · путь · файлов (SearchService.chatFolderIndex)
    var folderIndex = ""
    /// Финальный ответ строго по JSON-схеме Generative UI (`text.format: json_schema`).
    /// По умолчанию false — используется быстрый Markdown + Progressive Disclosure скилл (`load_ui_skill` + `render_ui`).
    var genUI = false
    /// Владелец хранилища — «Савин И. А.»: строкой в инструкции. nil — неизвестен
    var ownerName: String?
    /// Уровень рассуждения вместо выбранного чипом — для живой проверки
    var reasoningOverride: String?
    /// Быстрый режим Luna (service_tier fast). Живая проверка сравнивает с обычным
    var fastTier = true
    /// Сколько токенов ушло за сессию — по usage ответов
    private(set) var usage = CloudChatUsage()
    private let log = Logger(subsystem: "com.ilyaqa.LocalDrive", category: "cloud-chat")

    var configuration: Configuration
    private let session: URLSession
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let tools: CloudChatTools
    /// Для шагов на экране: название документа по id из аргументов
    private let search: SearchService
    /// «Карточки»: их опись — в инструкции, работа с ними — инструментами
    var facts: FactStore? {
        get { tools.facts }
        set { tools.facts = newValue }
    }
    /// Вложения текущего чата: доступны инструменту view_attachment
    var inbox: ChatAttachmentInbox? {
        get { tools.inbox }
        set { tools.inbox = newValue }
    }
    /// Прошлые ходы разговора в формате сервиса — только в памяти
    private(set) var history: [CloudJSON] = []
    /// Чьей модели история: у другого сервиса другой формат, у другой модели
    /// OpenAI — свой набор уровней рассуждения
    private var historyModel: CloudChatModel?
    private var dialectState = CloudChatDialectState()
    /// Отказы сервера от необязательных полей: дальше в этой сессии без них
    private var options = CloudChatOptions()
    /// Замороженный на сессию префикс (`developer[0]`): не переписывается между ходами
    /// ради стабильного кэша и сохранности reasoning (`keep-prefix-unchanged`).
    private var sessionSystem: CloudChatSystem?
    private var sessionGenUI: Bool?
    /// Последний отправленный снимок описи/даты — для вычисления append-only дельты
    private var lastVaultSnapshot: (vault: String, today: String)?
    /// Решения пользователя («Принять»/«Отклонить»/«Сохранить»), нажатые во время стрима,
    /// буферизуются и дописываются в `finish()`, чтобы не теряться при гонке.
    private var pendingDecisions: [String] = []
    private var isResponding = false

    init(
        configuration: Configuration,
        search: SearchService,
        proposals: FileProposalMaker? = nil,
        inbox: ChatAttachmentInbox? = nil,
        session: URLSession = .shared,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .milliseconds(max(1, Int(seconds * 1000))))
        }
    ) {
        self.configuration = configuration
        self.session = session
        self.sleep = sleep
        self.search = search
        tools = CloudChatTools(search: search, proposals: proposals, inbox: inbox)
    }

    /// Инструкция этого разговора частями — та же, что уйдёт с вопросом
    private func systemParts(genUI: Bool) -> CloudChatSystem {
        Self.parts(documentIndex, genUI: genUI, owner: ownerName, facts: CloudChatFactTools.index(facts), folders: folderIndex)
    }

    /// Прогреть кэш префикса: правила, опись, инструменты и схема ответа
    /// уходят заранее, без вопроса, и первый вопрос не ждёт их разбора.
    /// Запись живёт 12 часов: прогрев повторяется, только когда префикс
    /// изменился (документы, владелец, модель) или срок подходит к концу.
    /// Ошибка прогрева ничего не ломает — вопрос просто прочтёт префикс сам
    func prewarm(now: Date = Date()) async {
        prepareHistory()
        var state = dialectState
        if state.baseLevel == nil, configuration.provider == .openAI { state.baseLevel = OpenAIChatDialect.baseLevel }
        var options = options
        options.fastTier = options.fastTier && fastTier
        let genUI = genUI && options.genUI
        let system = systemParts(genUI: genUI)
        // Отметка — по всему, что входит в кэшируемый префикс, кроме даты: она
        // идёт после отметок кэша, и её смена прогрева не требует
        var undated = system
        undated.today = ""
        guard let request = dialect.prewarmRequest(system: system, configuration: configuration, state: state, options: options, genUI: genUI),
              let body = dialect.prewarmRequest(system: undated, configuration: configuration, state: state, options: options, genUI: genUI)?.httpBody
        else { return }
        let key = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        if let warm = Self.warmPrefix, warm.key == key, warm.until > now { return }
        do {
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            if let usage = CloudJSON.parse(data)?["usage"] { self.usage += CloudChatUsage(usage: usage) }
            Self.warmPrefix = (key, now.addingTimeInterval(Self.warmLifetime))
        } catch {
            return
        }
    }

    /// Отметка «префикс прогрет»: хеш тела прогрева и до каких пор. Запись в
    /// кэш живёт не меньше 12 часов — повтор чуть раньше, с запасом
    static let warmLifetime: TimeInterval = 11 * 3600
    private static var warmPrefix: (key: String, until: Date)? {
        get {
            guard let key = UserDefaults.standard.string(forKey: "chat.warmPrefix.key"),
                  let until = UserDefaults.standard.object(forKey: "chat.warmPrefix.until") as? Date else { return nil }
            return (key, until)
        }
        set {
            UserDefaults.standard.set(newValue?.key, forKey: "chat.warmPrefix.key")
            UserDefaults.standard.set(newValue?.until, forKey: "chat.warmPrefix.until")
        }
    }

    func reset() {
        history = []
        historyModel = nil
        dialectState = CloudChatDialectState()
        sessionSystem = nil
        sessionGenUI = nil
        lastVaultSnapshot = nil
        pendingDecisions = []
        tools.forgetSensitive()
    }

    private var dialect: any CloudChatDialect {
        switch configuration.provider {
        case .openAI: OpenAIChatDialect()
        case .gemini: GeminiChatDialect()
        }
    }

    /// Модель или сервис сменились: история другого сервиса не подходит, а у
    /// OpenAI сбрасываются уровни рассуждения — у Sol и Astra нет «none»
    private func prepareHistory() {
        guard historyModel != configuration.model else { return }
        if historyModel?.provider != configuration.model.provider {
            history = []
            sessionSystem = nil
            sessionGenUI = nil
            lastVaultSnapshot = nil
        } else {
            history = history.filter { $0["type"]?.string != "configuration_update" }
        }
        dialectState = CloudChatDialectState()
        historyModel = configuration.model
    }

    /// Ход, на который ответило не облако: быстрый ответ правил или
    /// остановленный ответ. Модель должна знать, что человек уже видел, —
    /// иначе «а адрес?» после него ей не к чему отнести
    func record(question: String, answer: String) {
        prepareHistory()
        history = dialect.appending(note: question, answer: answer, to: history)
    }

    /// Решение пользователя по карточке предложения («Принять» / «Отклонить» / «Сохранить»),
    /// чтобы агент в следующем сообщении видел, что именно произошло. Безопасно при нажатии
    /// во время активного стрима: события буферизуются и сливаются в `finish()`.
    func recordDecision(_ text: String) {
        if isResponding {
            pendingDecisions.append(text)
            return
        }
        guard !history.isEmpty else { return }
        prepareHistory()
        history = dialect.appending(event: text, to: history)
    }

    /// Маска номеров документов, прошедших через инструменты
    func mask(_ text: String) -> String {
        tools.mask(text)
    }

    /// Перестроить блок интерфейса: модель видит переписку, блок и значения
    /// состояния, но этот ход в историю не попадает. Возвращает JSON блока
    func regenerate(block: JSONValue, instruction: String?, state: GenUIStateSnapshot) async throws -> JSONValue? {
        let request = CloudChatGenUI.regenerateRequest(block: block, instruction: instruction, state: state)
        let previousGenUI = genUI
        genUI = true
        defer { genUI = previousGenUI }
        let reply = try await respond(to: request, commit: false)
        guard let json = try? JSONValue(Data(reply.text.utf8)) else { return nil }
        return json["blocks"]?[0]
    }

    /// Ответ на сообщение: раунды «модель → инструменты → модель», пока модель
    /// не даст финальный ответ (не больше `maxRounds` раундов).
    /// `commit: false` — ход не остаётся в истории (перестройка блока)
    func respond(
        to text: String,
        attachments: [CloudChatAttachment] = [],
        commit: Bool = true,
        onEvent: @escaping @MainActor (CloudChatEvent) -> Void = { _ in }
    ) async throws -> CloudChatReply {
        prepareHistory()
        isResponding = true
        defer { isResponding = false }

        let dialect = dialect
        let genUI = genUI
        let usesGenUIInitial = genUI && self.options.genUI
        // Только вложения ТЕКУЩЕГО сообщения повышают effort — старые файлы в ящике
        // больше не «залипают» на все последующие вопросы разговора.
        let level = reasoningOverride
            ?? configuration.reasoning.level(for: configuration.model, message: text, hasAttachments: !attachments.isEmpty, interface: usesGenUIInitial)

        // Замороженный append-only префикс: начальный `developer[0]` фиксируется на сессию,
        // а любые изменения описи/папок/карточек/владельца/даты дописываются в конец истории.
        let currentSystem = systemParts(genUI: usesGenUIInitial)
        let activeSystem: CloudChatSystem
        var baseHistory = dialect.withoutOldImages(history)
        var nextSnapshot = lastVaultSnapshot
        if commit, let frozen = sessionSystem, sessionGenUI == usesGenUIInitial {
            activeSystem = frozen
            if let prev = lastVaultSnapshot, (prev.vault != currentSystem.vault || prev.today != currentSystem.today) {
                let delta = Self.vaultDelta(from: prev, to: (currentSystem.vault, currentSystem.today))
                if !delta.isEmpty {
                    baseHistory = dialect.appending(event: delta, to: baseHistory)
                }
                nextSnapshot = (currentSystem.vault, currentSystem.today)
            }
        } else {
            activeSystem = currentSystem
            if commit {
                sessionSystem = currentSystem
                sessionGenUI = usesGenUIInitial
                nextSnapshot = (currentSystem.vault, currentSystem.today)
            }
        }
        // Слить решения, которые могли накопиться между ходами
        if !pendingDecisions.isEmpty {
            for decision in pendingDecisions {
                baseHistory = dialect.appending(event: decision, to: baseHistory)
            }
            pendingDecisions.removeAll()
        }

        let messageText = Self.composeUserMessage(text: text, attachments: attachments)
        var state = dialectState
        let imageDetail = self.options.originalVision ? "original" : "high"
        var items = dialect.appending(user: messageText, attachments: attachments, level: level, imageDetail: imageDetail,
                                      to: baseHistory, state: &state)

        let round = RoundState()
        let started = Date()
        let usageBefore = usage
        var thinkingSeconds: Double?
        var firstToken: Double?
        var firstCard: Double?
        var rounds = 0
        var calledTools: [String] = []
        var finishedCleanly = false
        var lastIncompleteReason: String?
        var lastStatus: CloudChatTurn.Status = .completed
        defer {
            let total = Date().timeIntervalSince(started)
            #if DEBUG
            log.debug("облачный чат: первый токен \(firstToken ?? -1, format: .fixed(precision: 2)) с, первая карточка \(firstCard ?? -1, format: .fixed(precision: 2)) с, всего \(total, format: .fixed(precision: 2)) с, раундов \(rounds), рассуждение \(level, privacy: .public), \(self.configuration.model.rawValue, privacy: .public)")
            #endif
            if finishedCleanly {
                let deltaIn = max(0, usage.inputTokens - usageBefore.inputTokens)
                let deltaCached = max(0, usage.cachedTokens - usageBefore.cachedTokens)
                let deltaOut = max(0, usage.outputTokens - usageBefore.outputTokens)
                let deltaReasoning = max(0, usage.reasoningTokens - usageBefore.reasoningTokens)
                let deltaShortCache = max(0, usage.shortCacheWriteTokens - usageBefore.shortCacheWriteTokens)
                let deltaLongCache = max(0, usage.longCacheWriteTokens - usageBefore.longCacheWriteTokens)
                var meta: [String: String] = [
                    "provider": configuration.provider.rawValue,
                    "model": configuration.model.rawValue,
                    "effort": level,
                    "rounds": "\(rounds)",
                    "tools": calledTools.isEmpty ? "none" : calledTools.joined(separator: ","),
                    "attachments": "\(attachments.count)",
                    "cards": "\(round.cards.count)",
                    "genUI": genUI && self.options.genUI ? "true" : (round.genUI != nil ? "skill" : "false"),
                    "totalSec": String(format: "%.2f", total),
                    "firstTokenSec": firstToken.map { String(format: "%.2f", $0) } ?? "-",
                    "inputTokens": "\(deltaIn)",
                    "cachedTokens": "\(deltaCached)",
                    "outputTokens": "\(deltaOut)",
                    "reasoningTokens": "\(deltaReasoning)",
                    "ttl30mWrite": "\(deltaShortCache)",
                    "ttl12hWrite": "\(deltaLongCache)",
                ]
                if let ctx = usage.lastReasoningContext { meta["reasoningContext"] = ctx }
                if let tier = usage.lastServiceTier { meta["serviceTier"] = tier }
                if let incomplete = lastIncompleteReason { meta["incompleteReason"] = incomplete }
                if !usage.lastInputTransformations.isEmpty {
                    meta["inputTransformations"] = usage.lastInputTransformations.joined(separator: ",")
                }
                AppTelemetry.live?.recordTiming(
                    "cloud-chat",
                    code: "turn_ok",
                    message: "Ответ облака за \(String(format: "%.1f", total)) с (\(rounds) раунд., \(calledTools.count) инстр.)",
                    meta: meta
                )
            }
        }
        func visible() {
            if thinkingSeconds == nil, !round.thoughts.isEmpty { thinkingSeconds = Date().timeIntervalSince(started) }
        }
        func finish(_ rawText: String, isRefusal: Bool = false, incompleteReason: String? = nil) -> CloudChatReply {
            finishedCleanly = true
            if commit {
                if !pendingDecisions.isEmpty {
                    for decision in pendingDecisions {
                        items = dialect.appending(event: decision, to: items)
                    }
                    pendingDecisions.removeAll()
                }
                history = items
                dialectState = state
                lastVaultSnapshot = nextSnapshot
            }
            if thinkingSeconds == nil, !round.thoughts.isEmpty { thinkingSeconds = Date().timeIntervalSince(started) }
            let usesGenUI = genUI && self.options.genUI
            if usesGenUI {
                return CloudChatReply(
                    text: rawText,
                    cards: round.cards,
                    thoughts: tools.mask(round.thoughts),
                    thinkingSeconds: thinkingSeconds,
                    genUI: round.genUI,
                    ownerSuggestion: round.ownerSuggestion,
                    sources: round.citedDocumentIDs,
                    isRefusal: isRefusal,
                    incompleteReason: incompleteReason
                )
            }
            let masked = tools.mask(rawText)
            let extracted = Self.extractCitations(from: masked)
            var mergedSources = extracted.ids
            for id in round.citedDocumentIDs where !mergedSources.contains(id) {
                mergedSources.append(id)
            }
            return CloudChatReply(
                text: extracted.cleaned,
                cards: round.cards,
                thoughts: tools.mask(round.thoughts),
                thinkingSeconds: thinkingSeconds,
                genUI: round.genUI,
                ownerSuggestion: round.ownerSuggestion,
                sources: Array(mergedSources.prefix(5)),
                isRefusal: isRefusal,
                incompleteReason: incompleteReason
            )
        }

        var nudged = false
        for _ in 0..<Self.maxRounds {
            rounds += 1
            round.answer = ""
            round.refusal = ""
            round.early = [:]
            var seen = 0
            let request = {
                var options = self.options
                options.fastTier = options.fastTier && self.fastTier
                let reqGenUI = genUI && options.genUI
                let sys = (reqGenUI == usesGenUIInitial) ? activeSystem : self.systemParts(genUI: reqGenUI)
                return dialect.request(history: items, system: sys,
                                       configuration: self.configuration, level: level, state: state, options: options,
                                       genUI: reqGenUI)
            }
            let turn = try await stream(request, dialect: dialect, onStage: { onEvent(.step(.think, $0)) }) { delta in
                if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                if delta.thought {
                    round.thoughts += delta.text
                    onEvent(.thoughts(self.tools.mask(round.thoughts)))
                } else if delta.refusal {
                    visible()
                    round.refusal += delta.text
                    onEvent(.text(self.tools.mask(round.refusal)))
                } else {
                    visible()
                    round.answer += delta.text
                    let reqGenUI = genUI && self.options.genUI
                    if reqGenUI {
                        onEvent(.answerDelta(delta.text))
                    } else {
                        let cleaned = Self.extractCitations(from: self.tools.mask(round.answer)).cleaned
                        onEvent(.text(cleaned))
                    }
                }
            } onCall: { call in
                let index = seen
                seen += 1
                guard call.name == "show_cards" else { return }
                await self.announce(call, onEvent: onEvent)
                await self.run(call, index: index, round: round, onEvent: onEvent)
                if !round.cards.isEmpty {
                    visible()
                    if firstCard == nil { firstCard = Date().timeIntervalSince(started) }
                }
            }
            lastStatus = turn.status
            items = dialect.appending(turn: turn, to: items)
            if round.answer.isEmpty, turn.calls.isEmpty, let extracted = Self.assistantText(in: turn.items), !extracted.isEmpty {
                round.answer = extracted
                let reqGenUI = genUI && self.options.genUI
                if reqGenUI {
                    onEvent(.answerDelta(extracted))
                } else {
                    onEvent(.text(Self.extractCitations(from: self.tools.mask(extracted)).cleaned))
                }
            }

            // Отказ модели (refusal) — показываем честно без GenUI-парсера и без повторного nudge
            if turn.status == .refused || (!round.refusal.isEmpty && round.answer.isEmpty && turn.calls.isEmpty) {
                let text = round.refusal.isEmpty ? round.answer : round.refusal
                return finish(text, isRefusal: true)
            }

            // Неполный ответ (max_output_tokens / content_filter) или обрыв SSE без терминального события:
            // незавершённые вызовы инструментов не исполняем.
            switch turn.status {
            case .incomplete(let reason):
                lastIncompleteReason = reason ?? "unknown"
                AppTelemetry.live?.recordError(
                    category: "cloud-chat",
                    code: "response_incomplete",
                    message: "Неполный ответ модели: \(lastIncompleteReason ?? "unknown")",
                    level: .warn,
                    meta: ["model": configuration.model.rawValue, "reason": lastIncompleteReason ?? "unknown"],
                    scheduleUrgentFlush: false
                )
                return finish(round.answer, incompleteReason: lastIncompleteReason)
            case .transportEOF:
                lastIncompleteReason = "transport_eof"
                if round.answer.isEmpty && round.cards.isEmpty && round.genUI == nil {
                    throw CloudFailure.network
                }
                return finish(round.answer, incompleteReason: lastIncompleteReason)
            case .completed, .refused:
                break
            }

            // Пустой ответ без карточек и без виджета — однократная техническая подсказка от developer
            if turn.calls.isEmpty, !nudged, round.cards.isEmpty, round.genUI == nil,
               Self.isEmptyAnswer(round.answer, genUI: genUI && self.options.genUI) {
                nudged = true
                onEvent(.newResponse)
                items = dialect.appending(event: Self.emptyAnswerNudge, to: items)
                continue
            }
            guard !turn.calls.isEmpty else { return finish(round.answer) }

            var results: [(call: CloudChatCall, result: CloudJSON)] = []
            var allShowCardsShown = !turn.calls.isEmpty
            for (index, call) in turn.calls.enumerated() {
                calledTools.append(call.name)
                onEvent(.tool(call.name))
                if round.early[index] == nil {
                    await announce(call, onEvent: onEvent)
                    await run(call, index: index, round: round, onEvent: onEvent)
                    if !round.cards.isEmpty || round.genUI != nil {
                        visible()
                        if firstCard == nil { firstCard = Date().timeIntervalSince(started) }
                    }
                }
                let outcome = round.early[index] ?? (result: [:], shown: false)
                results.append((call, outcome.result))
                if call.name != "show_cards" || !outcome.shown { allShowCardsShown = false }
            }
            let toolImageDetail = self.options.originalVision ? "original" : "high"
            items = dialect.appending(results: results, imageDetail: toolImageDetail, to: items)
            // Если модель в том же раунде уже показала карточки через `show_cards` и написала
            // ответ (или у Gemini завершила ход карточками), лишний раунд не нужен.
            let hasAnswerText = !round.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if allShowCardsShown && (hasAnswerText || configuration.provider == .gemini) {
                return finish(round.answer)
            }
        }
        AppTelemetry.live?.recordError(
            category: "cloud-chat",
            code: "max_rounds_exceeded",
            message: "Достигнут лимит раундов (\(Self.maxRounds))",
            meta: ["tools": calledTools.joined(separator: ","), "model": configuration.model.rawValue]
        )
        return finish(round.answer.isEmpty ? "Не успел собрать ответ — уточните вопрос." : round.answer, incompleteReason: "max_rounds")
    }

    /// Запасное извлечение текста ассистента из `response.completed.output`, если поток пришёл без дельт
    private static func assistantText(in items: [CloudJSON]) -> String? {
        var parts: [String] = []
        for item in items {
            if item["type"]?.string == "message", item["role"]?.string == "assistant" {
                for chunk in item["content"]?.array ?? [] {
                    if chunk["type"]?.string == "output_text", let text = chunk["text"]?.string, !text.isEmpty {
                        parts.append(text)
                    }
                }
            } else if let text = item["text"]?.string, item["thought"]?.bool != true, !text.isEmpty {
                parts.append(text)
            }
        }
        return parts.isEmpty ? nil : parts.joined()
    }

    /// Вычисляет компактную append-only дельту состояния хранилища/даты, чтобы не переписывать `developer[0]`.
    private static func vaultDelta(from previous: (vault: String, today: String), to current: (vault: String, today: String)) -> String {
        var notes: [String] = []
        if previous.today != current.today {
            notes.append("Обновление даты: \(current.today)")
        }
        if previous.vault != current.vault {
            let oldLines = Set(previous.vault.split(separator: "\n").map(String.init))
            let newLines = current.vault.split(separator: "\n").map(String.init)
            let newSet = Set(newLines)
            let added = newLines.filter { !oldLines.contains($0) && !$0.hasPrefix("<") && !$0.hasPrefix("</") }
            let removed = oldLines.filter { !newSet.contains($0) && !$0.hasPrefix("<") && !$0.hasPrefix("</") }.sorted()
            var parts: [String] = ["Обновление состояния хранилища (актуальнее начального снимка):"]
            if !added.isEmpty {
                parts.append("Добавлено / обновлено:\n" + added.prefix(40).map { "+ \($0)" }.joined(separator: "\n"))
            }
            if !removed.isEmpty {
                parts.append("Убрано / изменено:\n" + removed.prefix(20).map { "- \($0)" }.joined(separator: "\n"))
            }
            notes.append(parts.joined(separator: "\n"))
        }
        return notes.joined(separator: "\n\n")
    }

    /// Собирает текст хода пользователя вместе со списком и извлечённым текстом вложений.
    /// Если человек прислал файлы без подписи — не подменяем его слова навязанным вопросом.
    private static func composeUserMessage(text: String, attachments: [CloudChatAttachment]) -> String {
        guard !attachments.isEmpty else { return text }
        let items = attachments.map { item -> String in
            let pages = item.totalPages > 1 ? " (\(item.totalPages) стр.)" : ""
            return "\(item.id) — «\(item.name)»\(pages)"
        }.joined(separator: ", ")
        var parts: [String] = []
        if !text.isEmpty { parts.append(text) }
        parts.append("Вложения: " + items)
        for item in attachments {
            if item.totalPages > item.pages.count, !item.pages.isEmpty {
                parts.append("Для \(item.id) показаны первые \(item.pages.count) из \(item.totalPages) стр.; остальные можно открыть через view_attachment(id: \"\(item.id)\", pages: [...]).")
            }
            if let extracted = item.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines), !extracted.isEmpty {
                let truncNote = item.textTruncated
                    ? " [обрезано: показано \(extracted.count) из \(item.totalTextChars) симв.; продолжение — view_attachment(id: \"\(item.id)\", char_offset: \(extracted.count))]"
                    : ""
                parts.append("Текст вложения \(item.id) («\(item.name)»)\(truncNote):\n\(extracted)")
            } else if let ocr = item.localOCRText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                parts.append("Локальный OCR вложения \(item.id) («\(item.name)», сверяй с картинкой):\n\(String(ocr.prefix(4000)))")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Шаг на экране — до того, как инструмент начнёт работу
    private func announce(_ call: CloudChatCall, onEvent: @MainActor (CloudChatEvent) -> Void) async {
        guard let (kind, text) = await CloudChatSteps.step(for: call.name, arguments: call.arguments, search: search, facts: facts, inbox: tools.inbox) else { return }
        onEvent(.step(kind, text))
    }

    /// Инструмент и его побочные эффекты: карточки, нативный GenUI-виджет, владелец и источники.
    private func run(_ call: CloudChatCall, index: Int, round: RoundState, onEvent: @MainActor (CloudChatEvent) -> Void) async {
        var effects = CloudChatToolEffects(
            cards: round.cards,
            genUI: round.genUI,
            ownerSuggestion: round.ownerSuggestion,
            citedDocumentIDs: round.citedDocumentIDs
        )
        let beforeCards = effects.cards.count
        let beforeGenUI = effects.genUI
        let beforeOwner = effects.ownerSuggestion
        let result = await tools.run(call.name, arguments: call.arguments, effects: &effects)
        round.cards = effects.cards
        round.genUI = effects.genUI
        round.ownerSuggestion = effects.ownerSuggestion
        round.citedDocumentIDs = effects.citedDocumentIDs
        let shown = effects.cards.count > beforeCards || (effects.genUI != nil && effects.genUI != beforeGenUI)
        round.early[index] = (result, shown)
        if effects.cards.count > beforeCards {
            onEvent(.cards(Array(effects.cards[beforeCards...])))
        }
        if let doc = effects.genUI, doc != beforeGenUI {
            onEvent(.genUI(doc))
        }
        if let owner = effects.ownerSuggestion, owner != beforeOwner {
            onEvent(.ownerSuggestion(owner))
        }
    }

    /// `facts` — опись «Карточек» без значений (CloudChatFactTools.index)
    static func system(_ index: String, genUI: Bool = false, owner: String? = nil, facts: String = "", today: Date = Date()) -> String {
        parts(index, genUI: genUI, owner: owner, facts: facts, today: today).text
    }

    /// Инструкция частями: правила, хранилище (в `<vault_index>`), дата — от редко меняющегося к ежедневному.
    static func parts(_ index: String, genUI: Bool = false, owner: String? = nil, facts: String = "", folders: String = "",
                      today: Date = Date()) -> CloudChatSystem {
        let ownerLine = owner.map { "Владелец хранилища: \($0). «Мой паспорт», «мои права», «мне» — о его документах; «сколько у меня … и чьи», «что у меня есть» — обо всём хранилище." }
            ?? "Владелец хранилища неизвестен. На «мой паспорт», «мои документы» при документах нескольких людей не угадывай — спроси, чей, вариантами с именами. Если человек представится («Я Илья»), предложи запомнить владельца через propose_set_owner."
        let day = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: today)
        let dateLine = String(format: "Сегодня %02d.%02d.%04d — возраст и сроки считай от этой даты.", day.day ?? 1, day.month ?? 1, day.year ?? 2026)
        let rules = (genUI ? CloudChatGenUI.system : CloudChatPrompt.system) + "\n" + CloudChatFactTools.instruction
        let lines = index.split(separator: "\n").map { line -> String in
            let text = String(line)
            return text.hasPrefix("…") ? text : LocalAgentPrompt.labeled(text, withType: true)
        }
        var vaultBody = ownerLine
        if !lines.isEmpty { vaultBody += "\n\nДокументы хранилища:\n" + lines.joined(separator: "\n") }
        if !folders.isEmpty { vaultBody += "\n\nПапки (id · путь · файлов) — для переноса бери id отсюда, без list_folders:\n" + folders }
        if !facts.isEmpty { vaultBody += "\n\nКарточки (id · название · поля):\n" + facts }
        let vault = "<vault_index>\n\(vaultBody)\n</vault_index>"
        return CloudChatSystem(rules: rules, vault: vault, today: dateLine)
    }

    // MARK: - Поток

    /// Запрос и поток ответа с автоповтором временных 429/5xx (с учётом `Retry-After`)
    /// и откатом неподдерживаемых необязательных опций при 400.
    private func stream(
        _ request: () -> URLRequest,
        dialect: any CloudChatDialect,
        onStage: (String) -> Void = { _ in },
        onDelta: (CloudChatDelta) -> Void,
        onCall: (CloudChatCall) async -> Void
    ) async throws -> CloudChatTurn {
        var transientAttempt = 0
        while true {
            let (bytes, response): (URLSession.AsyncBytes, URLResponse)
            let sent = Date()
            do {
                (bytes, response) = try await session.bytes(for: request())
                let waited = Date().timeIntervalSince(sent)
                if waited >= Self.slowStage { onStage("Соединение с облаком · \(Int(waited.rounded())) с") }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError where error.code == .timedOut {
                throw CloudChatTimeout(seconds: 60)
            } catch {
                throw CloudFailure.network
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                var body = Data()
                for try await byte in bytes { body.append(byte) }
                if let relaxed = dialect.relaxing(options, status: status, body: body) {
                    options = relaxed
                    continue
                }
                let failure = CloudResponseParser.failure(status: status, data: body) ?? CloudFailure.badResponse
                if Self.isRetryable(status: status, failure: failure), transientAttempt < Self.maxTransientRetries {
                    transientAttempt += 1
                    let retryAfter = Self.retryAfterSeconds(http)
                    let base = pow(2.0, Double(transientAttempt - 1)) // 1s, 2s
                    let jitter = Double.random(in: 0.0...0.35)
                    let delay = min(15.0, max(retryAfter ?? 0, base + jitter))
                    onStage("Облако занято — повторяю через \(max(1, Int(delay.rounded()))) с")
                    try await sleep(delay)
                    continue
                }
                throw failure
            }
            do {
                let answered = Date()
                var started = false
                let turn = try await dialect.read(bytes.lines, onDelta: { delta in
                    if !started {
                        started = true
                        let waited = Date().timeIntervalSince(answered)
                        if waited >= Self.slowStage { onStage("Облако начало отвечать через \(Int(waited.rounded())) с") }
                    }
                    onDelta(delta)
                }, onCall: onCall)
                usage += turn.usage
                if turn.items.isEmpty && turn.status != .transportEOF { throw CloudFailure.badResponse }
                return turn
            } catch let failure as CloudFailure {
                if failure == .overloaded, transientAttempt < Self.maxTransientRetries {
                    transientAttempt += 1
                    let delay = pow(2.0, Double(transientAttempt - 1)) + Double.random(in: 0.0...0.35)
                    onStage("Облако занято — повторяю через \(max(1, Int(delay.rounded()))) с")
                    try await sleep(delay)
                    continue
                }
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError where error.code == .timedOut {
                throw CloudChatTimeout(seconds: 60)
            } catch {
                throw CloudFailure.network
            }
        }
    }

    private static func isRetryable(status: Int, failure: CloudFailure) -> Bool {
        if failure == .quotaExceeded || failure == .keyRejected || failure == .regionUnavailable || failure == .modelNotFound {
            return false
        }
        return status == 429 || (500...599).contains(status) || failure == .overloaded
    }

    private static func retryAfterSeconds(_ response: HTTPURLResponse?) -> TimeInterval? {
        guard let raw = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = TimeInterval(raw), seconds > 0 else { return nil }
        return seconds
    }
}

/// Что копится за раунд: карточки, виджет GenUI, владелец, источники, текст и рассуждение
@MainActor
private final class RoundState {
    var cards: [ChatCard] = []
    var genUI: GenUIDocument?
    var ownerSuggestion: OwnerSuggestion?
    var citedDocumentIDs: [Int64] = []
    var thoughts = ""
    var answer = ""
    var refusal = ""
    var early: [Int: (result: CloudJSON, shown: Bool)] = [:]
}

// MARK: - Сервисы

/// Кусок потока: текст ответа, отказ или итог рассуждения
struct CloudChatDelta {
    let text: String
    let thought: Bool
    let refusal: Bool

    init(text: String, thought: Bool, refusal: Bool = false) {
        self.text = text
        self.thought = thought
        self.refusal = refusal
    }
}

/// Вызов инструмента: аргументы уже без null — строгая схема OpenAI шлёт null
/// вместо пропущенного поля
struct CloudChatCall {
    let id: String?
    let name: String
    let arguments: CloudJSON
}

/// Ход модели: элементы ответа дословно, вызовы инструментов, статус завершения и usage
struct CloudChatTurn {
    enum Status: Equatable, Sendable {
        case completed
        case incomplete(reason: String?)
        case refused
        case transportEOF
    }

    var items: [CloudJSON] = []
    var calls: [CloudChatCall] = []
    var usage = CloudChatUsage()
    var status: Status = .completed
}

/// Расход токенов и безопасная диагностика по ответам сервиса (без текста документов)
struct CloudChatUsage: Equatable, Sendable {
    var requests = 0
    var inputTokens = 0
    /// Из них прочитано из кэша
    var cachedTokens = 0
    /// Из них записано в кэш: на 30 минут — 1,25× цены входа, на 12 часов — 2,5×
    var cacheWriteTokens = 0
    var shortCacheWriteTokens = 0
    var longCacheWriteTokens = 0
    var outputTokens = 0
    var reasoningTokens = 0
    var lastResponseID: String? = nil
    var lastReasoningContext: String? = nil
    var lastServiceTier: String? = nil
    var lastInputTransformations: [String] = []

    /// usage ответа OpenAI: input_tokens_details / output_tokens_details / метаданные ответа
    init(usage: CloudJSON, response: CloudJSON? = nil) {
        requests = 1
        inputTokens = usage["input_tokens"]?.int ?? 0
        cachedTokens = usage["input_tokens_details"]?["cached_tokens"]?.int ?? 0
        cacheWriteTokens = usage["input_tokens_details"]?["cache_write_tokens"]?.int ?? 0
        shortCacheWriteTokens = usage["input_tokens_details"]?["cache_write_tokens_details"]?["ttl_30m_tokens"]?.int ?? 0
        longCacheWriteTokens = usage["input_tokens_details"]?["cache_write_tokens_details"]?["ttl_12h_tokens"]?.int ?? 0
        outputTokens = usage["output_tokens"]?.int ?? 0
        reasoningTokens = usage["output_tokens_details"]?["reasoning_tokens"]?.int ?? 0
        if let response {
            lastResponseID = response["id"]?.string
            lastReasoningContext = response["reasoning"]?["context"]?.string
            lastServiceTier = response["service_tier"]?.string
            if let transforms = response["input_transformations"]?.array {
                lastInputTransformations = transforms.compactMap { $0["reason"]?.string ?? $0["type"]?.string }
            }
        }
    }

    init(requests: Int = 0, inputTokens: Int = 0, cachedTokens: Int = 0, outputTokens: Int = 0) {
        self.requests = requests
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
    }

    static func += (lhs: inout CloudChatUsage, rhs: CloudChatUsage) {
        lhs.requests += rhs.requests
        lhs.inputTokens += rhs.inputTokens
        lhs.cachedTokens += rhs.cachedTokens
        lhs.cacheWriteTokens += rhs.cacheWriteTokens
        lhs.shortCacheWriteTokens += rhs.shortCacheWriteTokens
        lhs.longCacheWriteTokens += rhs.longCacheWriteTokens
        lhs.outputTokens += rhs.outputTokens
        lhs.reasoningTokens += rhs.reasoningTokens
        if let id = rhs.lastResponseID { lhs.lastResponseID = id }
        if let ctx = rhs.lastReasoningContext { lhs.lastReasoningContext = ctx }
        if let tier = rhs.lastServiceTier { lhs.lastServiceTier = tier }
        if !rhs.lastInputTransformations.isEmpty { lhs.lastInputTransformations = rhs.lastInputTransformations }
    }
}

/// Системная инструкция частями. У OpenAI это три блока сообщения developer:
/// правила неизменны, опись хранилища меняется вместе с документами, дата —
/// раз в сутки. Правила и опись — каждый со своей отметкой кэша на 12 часов,
/// дата — после них: её смена кэш не сбивает (docs/cloud-chat.md, «Кэш»)
struct CloudChatSystem: Equatable, Sendable {
    var rules: String
    var vault: String
    var today: String

    /// Одной строкой — для Gemini
    var text: String { [rules, vault, today].filter { !$0.isEmpty }.joined(separator: "\n\n") }
}

/// Уровень рассуждения OpenAI: на уровне запроса — постоянный для модели
/// (OpenAIChatDialect.baseLevel), а уровень вопроса — элементом
/// configuration_update перед ним.
struct CloudChatDialectState: Equatable {
    var baseLevel: String?
    var currentLevel: String?
}

/// Чего сервер не принял — и без чего дальше обходимся
struct CloudChatOptions: Equatable {
    /// reasoning.summary: «может потребоваться верификация организации»
    var summaries = true
    /// service_tier «fast»: проект может его не разрешать (400 Invalid service_tier)
    var fastTier = true
    /// configuration_update: уровень тогда меняется полем запроса
    var configurationUpdates = true
    /// Инструкция — сообщением developer с явной отметкой кэша (prompt_cache_breakpoint)
    var cacheBreakpoint = true
    /// Серверное сжатие длинной истории (`context_management: compaction`, совместимо со `store: false`)
    var compaction = true
    /// Высокое качество зрения `detail: "original"` для сканов/бланков с откатом на `"high"`
    var originalVision = true
    /// Ответ по строгой схеме Generative UI (когда `engine.genUI == true`).
    var genUI = true
}

/// Как говорить с конкретным облаком: запрос, поток ответа, история
@MainActor
protocol CloudChatDialect {
    func appending(user text: String, attachments: [CloudChatAttachment], level: String, imageDetail: String,
                   to history: [CloudJSON], state: inout CloudChatDialectState) -> [CloudJSON]
    /// Вопрос и ответ, данный без облака
    func appending(note question: String, answer: String, to history: [CloudJSON]) -> [CloudJSON]
    /// Событие интерфейса / дельта состояния хранилища
    func appending(event note: String, to history: [CloudJSON]) -> [CloudJSON]
    func request(history: [CloudJSON], system: CloudChatSystem, configuration: CloudChatEngine.Configuration, level: String,
                 state: CloudChatDialectState, options: CloudChatOptions, genUI: Bool) -> URLRequest
    /// Прогрев кэша префикса без ответа модели. nil — сервис так не умеет
    func prewarmRequest(system: CloudChatSystem, configuration: CloudChatEngine.Configuration, state: CloudChatDialectState,
                        options: CloudChatOptions, genUI: Bool) -> URLRequest?
    func read<Lines: AsyncSequence>(_ lines: Lines, onDelta: (CloudChatDelta) -> Void,
                                    onCall: (CloudChatCall) async -> Void) async throws -> CloudChatTurn where Lines.Element == String
    func appending(turn: CloudChatTurn, to history: [CloudJSON]) -> [CloudJSON]
    func appending(results: [(call: CloudChatCall, result: CloudJSON)], imageDetail: String, to history: [CloudJSON]) -> [CloudJSON]
    /// Подготовка истории перед новым ходом (для OpenAI — строго append-only, ничего не переписывает)
    func withoutOldImages(_ history: [CloudJSON]) -> [CloudJSON]
    /// Отказ от необязательного поля: с чем повторить. nil — повторять нечего
    func relaxing(_ options: CloudChatOptions, status: Int, body: Data) -> CloudChatOptions?
}

private func streamRequest(_ url: String, apiKey: (field: String, value: String), body: Data) -> URLRequest {
    var request = URLRequest(url: URL(string: url) ?? URL(string: "https://invalid.invalid")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(apiKey.value, forHTTPHeaderField: apiKey.field)
    request.httpBody = body
    return request
}

private func baseURL(_ configuration: CloudChatEngine.Configuration) -> String {
    configuration.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
}

/// Картинки и подписи кадров из результата инструмента (view_document/view_attachment):
/// результат без служебных полей и пары (label, base64)
func toolImages(_ result: CloudJSON) -> (CloudJSON, [(label: String?, base64: String)]) {
    guard case .object(var object) = result, let images = object["_images"]?.array else { return (result, []) }
    let labels = object["_image_labels"]?.array?.map(\.string) ?? []
    object["_images"] = nil
    object["_image_labels"] = nil
    let pairs = images.enumerated().compactMap { index, value -> (String?, String)? in
        guard let b64 = value.string else { return nil }
        let label = index < labels.count ? labels[index] : nil
        return (label, b64)
    }
    return (.object(object), pairs)
}

/// Строка SSE «data: …» — объект JSON. Строки «event: …» и пустые пропускаются
private func event(_ line: String) -> CloudJSON? {
    guard line.hasPrefix("data:") else { return CloudJSON.parse(Data(line.utf8)) }
    return CloudJSON.parse(Data(line.dropFirst(5).utf8))
}

// MARK: Gemini

/// Gemini API, streamGenerateContent (ai.google.dev, 12.10.2026). Части
/// ответа возвращаются в историю дословно — с thoughtSignature, иначе Gemini 3
/// отвечает 400. Роли user и model должны чередоваться
struct GeminiChatDialect: CloudChatDialect {
    func appending(user text: String, attachments: [CloudChatAttachment], level: String, imageDetail: String,
                   to history: [CloudJSON], state: inout CloudChatDialectState) -> [CloudJSON] {
        var parts: [CloudJSON] = []
        var sentImages = 0
        for attachment in attachments {
            for (index, jpeg) in attachment.pages.enumerated() where sentImages < 8 {
                parts.append(["text": .string("[Вложение \(attachment.id) («\(attachment.name)») · стр. \(index + 1)/\(attachment.totalPages)]")])
                parts.append(["inline_data": ["mime_type": "image/jpeg", "data": .string(jpeg.base64EncodedString())]])
                sentImages += 1
            }
        }
        parts.append(["text": .string(text)])
        return appendingUser(parts, to: history)
    }

    func appending(note question: String, answer: String, to history: [CloudJSON]) -> [CloudJSON] {
        appendingUser([["text": .string(question)]], to: history) + [["role": "model", "parts": [["text": .string(answer)]]]]
    }

    func appending(event note: String, to history: [CloudJSON]) -> [CloudJSON] {
        appendingUser([["text": .string("[\(note)]")]], to: history)
    }

    /// Прошлый ответ кончился карточками без текстового раунда: ход человека
    /// с результатами инструментов продолжается этим сообщением
    private func appendingUser(_ parts: [CloudJSON], to history: [CloudJSON]) -> [CloudJSON] {
        var contents = history
        if let last = contents.last, last["role"]?.string == "user", let previous = last["parts"]?.array {
            contents[contents.count - 1] = ["role": "user", "parts": .array(previous + parts)]
        } else {
            contents.append(["role": "user", "parts": .array(parts)])
        }
        return contents
    }

    func request(history: [CloudJSON], system: CloudChatSystem, configuration: CloudChatEngine.Configuration, level: String,
                 state: CloudChatDialectState, options: CloudChatOptions, genUI: Bool) -> URLRequest {
        let model = configuration.model.provider == .gemini ? configuration.model.rawValue : CloudChatModel.flash.rawValue
        let body: CloudJSON = [
            "system_instruction": ["parts": [["text": .string(system.text)]]],
            "contents": .array(history),
            "tools": [["functionDeclarations": CloudChatPrompt.tools]],
            "generationConfig": ["thinkingConfig": ["includeThoughts": true, "thinkingLevel": .string(level)]],
        ]
        return streamRequest("\(baseURL(configuration))/models/\(model):streamGenerateContent?alt=sse",
                             apiKey: ("x-goog-api-key", configuration.apiKey), body: body.data)
    }

    /// У Gemini прогрева префикса нет
    func prewarmRequest(system: CloudChatSystem, configuration: CloudChatEngine.Configuration, state: CloudChatDialectState,
                        options: CloudChatOptions, genUI: Bool) -> URLRequest? {
        nil
    }

    /// Каждая строка «data: …» — GenerateContentResponse. Части копятся
    /// дословно — их вернём в историю как есть
    func read<Lines: AsyncSequence>(_ lines: Lines, onDelta: (CloudChatDelta) -> Void,
                                    onCall: (CloudChatCall) async -> Void) async throws -> CloudChatTurn where Lines.Element == String {
        var turn = CloudChatTurn()
        for try await line in lines {
            guard let json = event(line) else { continue }
            if let error = json["error"] {
                throw CloudResponseParser.failure(status: 400, data: (["error": error] as CloudJSON).data) ?? CloudFailure.badResponse
            }
            for part in json["candidates"]?.array?.first?["content"]?["parts"]?.array ?? [] {
                turn.items.append(part)
                if let text = part["text"]?.string, !text.isEmpty {
                    onDelta(CloudChatDelta(text: text, thought: part["thought"]?.bool == true))
                }
                if let call = part["functionCall"], let name = call["name"]?.string {
                    let parsed = CloudChatCall(id: call["id"]?.string, name: name, arguments: (call["args"] ?? [:]).withoutNulls)
                    turn.calls.append(parsed)
                    await onCall(parsed)
                }
            }
        }
        return turn
    }

    func appending(turn: CloudChatTurn, to history: [CloudJSON]) -> [CloudJSON] {
        history + [["role": "model", "parts": .array(turn.items)]]
    }

    func appending(results: [(call: CloudChatCall, result: CloudJSON)], imageDetail: String, to history: [CloudJSON]) -> [CloudJSON] {
        var images: [(label: String?, base64: String)] = []
        var parts: [CloudJSON] = results.map { call, result in
            let (json, pictures) = toolImages(result)
            images += pictures
            var response: [String: CloudJSON] = ["name": .string(call.name), "response": json]
            if let id = call.id { response["id"] = .string(id) }
            return ["functionResponse": .object(response)]
        }
        for image in images {
            if let label = image.label { parts.append(["text": .string(label)]) }
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": .string(image.base64)]])
        }
        return history + [["role": "user", "parts": .array(parts)]]
    }

    func withoutOldImages(_ history: [CloudJSON]) -> [CloudJSON] {
        history.map { content in
            guard content["role"]?.string == "user", let parts = content["parts"]?.array,
                  parts.contains(where: { $0["inline_data"] != nil }) else { return content }
            let replaced: [CloudJSON] = parts.map { part in
                part["inline_data"] == nil ? part : ["text": "[изображение вложения — уже показано выше; при необходимости открой снова через view_attachment]"]
            }
            return ["role": "user", "parts": .array(replaced)]
        }
    }

    func relaxing(_ options: CloudChatOptions, status: Int, body: Data) -> CloudChatOptions? {
        nil
    }
}

// MARK: OpenAI

/// OpenAI Responses API (developers.openai.com, проверено 28.11.2026):
/// - `store: false` с полным дословным переигрыванием `response.output` (включая `encrypted_content` и `phase`);
/// - Строго append-only префикс (`developer[0]` заморожен, изменения и решения дописываются в конец,
///   отправленные картинки не мутируются) + `context_management: compaction` для длинных сессий;
/// - Инструменты в strict mode (`CloudSchema.strict` с `anyOf` для nullable `enum`/`array`/`object`).
struct OpenAIChatDialect: CloudChatDialect {
    /// Постоянный уровень рассуждения на уровне запроса — общий кэш-префикс;
    /// уровень конкретного вопроса задаётся `configuration_update` перед ним.
    static let baseLevel = "low"
    static let compactionThreshold = 80_000

    func appending(user text: String, attachments: [CloudChatAttachment], level: String, imageDetail: String,
                   to history: [CloudJSON], state: inout CloudChatDialectState) -> [CloudJSON] {
        var items = history
        if state.baseLevel == nil { state.baseLevel = Self.baseLevel }
        if (state.currentLevel ?? state.baseLevel) != level {
            items.append(["type": "configuration_update", "reasoning": ["effort": .string(level)]])
        }
        state.currentLevel = level
        var content: [CloudJSON] = [["type": "input_text", "text": .string(text)]]
        var sentImages = 0
        for attachment in attachments {
            if let raw = attachment.rawFile {
                content.append([
                    "type": "input_file",
                    "filename": .string(raw.filename),
                    "file_data": .string("data:\(raw.mimeType);base64,\(raw.data.base64EncodedString())"),
                ])
            }
            for (index, jpeg) in attachment.pages.enumerated() where sentImages < 8 {
                content.append(["type": "input_text", "text": .string("[Вложение \(attachment.id) («\(attachment.name)») · стр. \(index + 1)/\(attachment.totalPages)]")])
                content.append([
                    "type": "input_image",
                    "image_url": .string("data:image/jpeg;base64,\(jpeg.base64EncodedString())"),
                    "detail": .string(imageDetail),
                ])
                sentImages += 1
            }
        }
        items.append(["role": "user", "content": .array(content)])
        return items
    }

    func appending(note question: String, answer: String, to history: [CloudJSON]) -> [CloudJSON] {
        history + [
            ["role": "user", "content": .string(question)],
            ["role": "assistant", "content": .string(answer)],
        ]
    }

    func appending(event note: String, to history: [CloudJSON]) -> [CloudJSON] {
        history + [["role": "developer", "content": .string("[Событие интерфейса] \(note)")]]
    }

    func request(history: [CloudJSON], system: CloudChatSystem, configuration: CloudChatEngine.Configuration, level: String,
                 state: CloudChatDialectState, options: CloudChatOptions, genUI: Bool) -> URLRequest {
        var input = history
        var effort = state.baseLevel ?? Self.baseLevel
        if !options.configurationUpdates {
            input = input.filter { $0["type"]?.string != "configuration_update" }
            effort = state.currentLevel ?? level
        }
        // Если сервер отверг detail:"original", понижаем detail в истории на совместимый "high"
        if !options.originalVision {
            input = Self.downgradingImageDetail(input)
        }
        var body = Self.body(system: system, configuration: configuration, effort: effort, options: options, genUI: genUI)
        // Даже без prompt_cache_breakpoint системный промпт остаётся в `input[0]` (`role: "developer"`),
        // а НЕ переносится в top-level `instructions` (на GPT-6.2+ `instructions` идут после `input` и не кэшируются).
        body["input"] = .array([Self.developer(system, withBreakpoints: options.cacheBreakpoint)] + input)
        body["stream"] = true
        body["stream_options"] = ["include_obfuscation": false]
        return streamRequest("\(baseURL(configuration))/responses", apiKey: ("Authorization", "Bearer \(configuration.apiKey)"),
                             body: genUI ? CloudChatGenUI.body(.object(body)) : CloudJSON.object(body).data)
    }

    /// Прогрев кэша префикса (`prompt_cache_options.prewarm`)
    func prewarmRequest(system: CloudChatSystem, configuration: CloudChatEngine.Configuration, state: CloudChatDialectState,
                        options: CloudChatOptions, genUI: Bool) -> URLRequest? {
        guard options.cacheBreakpoint, options.configurationUpdates else { return nil }
        var body = Self.body(system: system, configuration: configuration, effort: state.baseLevel ?? Self.baseLevel, options: options, genUI: genUI)
        body["input"] = [Self.developer(system, withBreakpoints: true)]
        body["prompt_cache_options"] = ["mode": "implicit", "prewarm": true]
        return streamRequest("\(baseURL(configuration))/responses", apiKey: ("Authorization", "Bearer \(configuration.apiKey)"),
                             body: genUI ? CloudChatGenUI.body(.object(body)) : CloudJSON.object(body).data)
    }

    private static func body(system: CloudChatSystem, configuration: CloudChatEngine.Configuration, effort: String,
                             options: CloudChatOptions, genUI: Bool) -> [String: CloudJSON] {
        var reasoning: [String: CloudJSON] = ["effort": .string(effort)]
        if options.summaries { reasoning["summary"] = "auto" }
        var body: [String: CloudJSON] = [
            "model": .string(configuration.model.provider == .openAI ? configuration.model.rawValue : CloudChatModel.luna.rawValue),
            "tools": genUI ? genUITools : tools,
            "reasoning": .object(reasoning),
            "text": genUI ? ["verbosity": "medium", "format": CloudChatGenUI.textFormat] : ["verbosity": "medium"],
            "store": false,
            "max_output_tokens": 25_000,
        ]
        if options.cacheBreakpoint { body["prompt_cache_options"] = ["mode": "implicit"] }
        if options.compaction {
            body["context_management"] = [["type": "compaction", "compact_threshold": .number(Double(Self.compactionThreshold))]]
        }
        if configuration.model == .luna, options.fastTier { body["service_tier"] = "fast" }
        return body
    }

    /// Инструменты в формате Responses API: строгие схемы (`CloudSchema.strict`)
    static let tools: CloudJSON = .array((CloudChatPrompt.tools.array ?? []).map { declaration in
        [
            "type": "function",
            "name": declaration["name"] ?? "",
            "description": declaration["description"] ?? "",
            "parameters": CloudSchema.strict(declaration["parameters"] ?? ["type": "object", "properties": [:]]),
            "strict": true,
        ]
    })

    /// Системная инструкция сообщением developer: правила и опись — блоками с
    /// явной отметкой кэша на 12 часов (если поддерживается), дата — после них.
    static func developer(_ system: CloudChatSystem, withBreakpoints: Bool = true) -> CloudJSON {
        let breakpoint: CloudJSON = ["mode": "explicit", "ttl": "12h"]
        var rulesBlock: [String: CloudJSON] = ["type": "input_text", "text": .string(system.rules)]
        if withBreakpoints { rulesBlock["prompt_cache_breakpoint"] = breakpoint }
        var content: [CloudJSON] = [.object(rulesBlock)]
        if !system.vault.isEmpty {
            var vaultBlock: [String: CloudJSON] = ["type": "input_text", "text": .string("\n\n" + system.vault)]
            if withBreakpoints { vaultBlock["prompt_cache_breakpoint"] = breakpoint }
            content.append(.object(vaultBlock))
        }
        content.append(["type": "input_text", "text": .string("\n\n" + system.today)])
        return ["role": "developer", "content": .array(content)]
    }

    /// Для режима строгого JSON-конверта — без show_cards/render_ui/load_ui_skill
    static let genUITools: CloudJSON = .array((tools.array ?? []).filter {
        let name = $0["name"]?.string ?? ""
        return name != "show_cards" && name != "render_ui" && name != "load_ui_skill"
    })

    /// События SSE Responses API с чётким разграничением `completed` / `incomplete` / `refused` / `transportEOF`
    func read<Lines: AsyncSequence>(_ lines: Lines, onDelta: (CloudChatDelta) -> Void,
                                    onCall: (CloudChatCall) async -> Void) async throws -> CloudChatTurn where Lines.Element == String {
        var done: [Int: CloudJSON] = [:]
        var completed: [CloudJSON]?
        var tokens = CloudChatUsage(requests: 1)
        var calls: [CloudChatCall] = []
        var summaryPart: String?
        var status: CloudChatTurn.Status = .transportEOF
        var sawRefusal = false

        for try await line in lines {
            guard let json = event(line), let type = json["type"]?.string else { continue }
            switch type {
            case "response.reasoning_summary_text.delta":
                let part = "\(json["item_id"]?.string ?? "")#\(json["summary_index"]?.int ?? 0)"
                let separator = summaryPart.map { $0 == part ? "" : "\n\n" } ?? ""
                summaryPart = part
                if let delta = json["delta"]?.string { onDelta(CloudChatDelta(text: separator + delta, thought: true)) }
            case "response.output_text.delta":
                if let delta = json["delta"]?.string { onDelta(CloudChatDelta(text: delta, thought: false)) }
            case "response.refusal.delta":
                sawRefusal = true
                if let delta = json["delta"]?.string { onDelta(CloudChatDelta(text: delta, thought: false, refusal: true)) }
            case "response.output_item.done":
                guard let item = json["item"], let index = json["output_index"]?.int else { continue }
                done[index] = item
                if Self.containsRefusal(item) { sawRefusal = true }
                if let call = Self.call(item) {
                    calls.append(call)
                    await onCall(call)
                }
            case "response.completed":
                let response = json["response"]
                if let output = response?["output"]?.array, !output.isEmpty { completed = output }
                if let usage = response?["usage"] {
                    tokens = CloudChatUsage(usage: usage, response: response)
                }
                let hasRefusal = sawRefusal || (completed ?? []).contains(where: Self.containsRefusal)
                status = hasRefusal ? .refused : .completed
            case "response.incomplete":
                let response = json["response"]
                if let output = response?["output"]?.array, !output.isEmpty { completed = output }
                if let usage = response?["usage"] {
                    tokens = CloudChatUsage(usage: usage, response: response)
                }
                let reason = response?["incomplete_details"]?["reason"]?.string
                status = .incomplete(reason: reason)
            case "response.failed":
                throw Self.failure(json["response"]?["error"])
            case "error":
                throw Self.failure(json)
            default:
                continue
            }
        }
        let items = completed ?? done.keys.sorted().compactMap { done[$0] }
        if status == .completed, calls.isEmpty {
            calls = items.compactMap(Self.call)
        } else if status != .completed {
            // При incomplete / transportEOF / refused не исполняем незавершённые вызовы инструментов
            calls = []
        }
        return CloudChatTurn(items: items, calls: calls, usage: tokens, status: status)
    }

    private static func containsRefusal(_ item: CloudJSON) -> Bool {
        guard item["type"]?.string == "message" else { return false }
        return (item["content"]?.array ?? []).contains { $0["type"]?.string == "refusal" }
    }

    private static func call(_ item: CloudJSON) -> CloudChatCall? {
        guard item["type"]?.string == "function_call", let name = item["name"]?.string else { return nil }
        if let itemStatus = item["status"]?.string, itemStatus != "completed" { return nil }
        guard let rawArgs = item["arguments"]?.string,
              let parsed = CloudJSON.parse(Data(rawArgs.utf8)) else { return nil }
        return CloudChatCall(id: item["call_id"]?.string, name: name, arguments: parsed.withoutNulls)
    }

    /// Ошибка внутри потока: событие error или response.failed
    static func failure(_ error: CloudJSON?) -> CloudFailure {
        let code = error?["code"]?.string ?? ""
        let transient = ["server_error", "rate_limit_exceeded", "server_is_overloaded", "slow_down"].contains(code)
        return CloudResponseParser.failure(status: transient ? 503 : 400, data: (["error": error ?? [:]] as CloudJSON).data) ?? .badResponse
    }

    func appending(turn: CloudChatTurn, to history: [CloudJSON]) -> [CloudJSON] {
        history + turn.items
    }

    func appending(results: [(call: CloudChatCall, result: CloudJSON)], imageDetail: String, to history: [CloudJSON]) -> [CloudJSON] {
        history + results.map { call, result in
            let (json, images) = toolImages(result)
            let text = String(data: json.data, encoding: .utf8) ?? "{}"
            var parts: [CloudJSON] = [["type": "input_text", "text": .string(text)]]
            for image in images {
                if let label = image.label {
                    parts.append(["type": "input_text", "text": .string(label)])
                }
                parts.append([
                    "type": "input_image",
                    "image_url": .string("data:image/jpeg;base64,\(image.base64)"),
                    "detail": .string(imageDetail),
                ])
            }
            let output: CloudJSON = images.isEmpty ? .string(text) : .array(parts)
            return ["type": "function_call_output", "call_id": .string(call.id ?? ""), "output": output]
        }
    }

    /// OpenAI Responses API требует неизменяемого префикса (`keep-prefix-unchanged`):
    /// мутация прошлых `user` / `function_call_output` ломает кэш истории и сбрасывает
    /// reasoning на GPT-6.2+ (`prefix_mismatch`). Поэтому история остаётся append-only,
    /// а длинные сессии сжимаются серверным `context_management: compaction`.
    func withoutOldImages(_ history: [CloudJSON]) -> [CloudJSON] {
        history
    }

    private static func downgradingImageDetail(_ history: [CloudJSON]) -> [CloudJSON] {
        func patch(_ part: CloudJSON) -> CloudJSON {
            guard part["type"]?.string == "input_image", part["detail"]?.string == "original",
                  case .object(var obj) = part else { return part }
            obj["detail"] = "high"
            return .object(obj)
        }
        return history.map { item in
            guard case .object(var obj) = item else { return item }
            if let content = obj["content"]?.array {
                obj["content"] = .array(content.map(patch))
            }
            if let output = obj["output"]?.array {
                obj["output"] = .array(output.map(patch))
            }
            return .object(obj)
        }
    }

    func relaxing(_ options: CloudChatOptions, status: Int, body: Data) -> CloudChatOptions? {
        guard status == 400 else { return nil }
        let error = CloudJSON.parse(body)?["error"]
        let param = error?["param"]?.string?.lowercased() ?? ""
        let code = error?["code"]?.string?.lowercased() ?? ""
        let message = (error?["message"]?.string ?? CloudResponseParser.errorMessage(body)).lowercased()
        var relaxed = options
        if options.summaries, (param == "reasoning.summary" || (param.isEmpty && message.contains("reasoning") && message.contains("summary"))) {
            relaxed.summaries = false
        } else if options.fastTier, (param == "service_tier" || message.contains("service_tier")) {
            relaxed.fastTier = false
        } else if options.configurationUpdates, (param.contains("configuration_update") || message.contains("configuration_update")) {
            relaxed.configurationUpdates = false
        } else if options.cacheBreakpoint, (param.contains("prompt_cache") || message.contains("prompt_cache") || message.contains("breakpoint")) {
            relaxed.cacheBreakpoint = false
        } else if options.compaction, (param.contains("context_management") || message.contains("context_management") || message.contains("compaction")) {
            relaxed.compaction = false
        } else if options.originalVision, (param.contains("detail") || (message.contains("detail") && message.contains("original"))) {
            relaxed.originalVision = false
        } else if options.genUI, (param.hasPrefix("text.format") || message.contains("response_format") || (code == "invalid_json_schema" && message.contains("genui_answer"))) {
            relaxed.genUI = false
        } else {
            return nil
        }
        return relaxed
    }
}

// MARK: - Настройки по модели

extension CloudChatEngine.Configuration {
    /// Сервис — по модели: у каждой облачной модели он один
    init(baseURL: String, apiKey: String, model: CloudChatModel, reasoning: CloudChatReasoning) {
        self.init(provider: model.provider ?? .gemini, baseURL: baseURL, apiKey: apiKey, model: model, reasoning: reasoning)
    }
}
