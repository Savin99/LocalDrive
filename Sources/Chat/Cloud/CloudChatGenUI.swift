import Foundation

/// Generative UI в облачном чате (docs/genui.md):
/// - **Основной путь (Progressive Disclosure Skill):** чат по умолчанию отвечает живым
///   потоковым Markdown + быстрыми карточками (`show_cards`, `show_fact_card`), а когда
///   действительно полезен интерактивный виджет (калькулятор, график, таблица, форма,
///   сводка по хранилищу), агент сам вызывает `load_ui_skill` и рендерит его через `render_ui`.
/// - **Режим строгого JSON-конверта (`engine.genUI = true`):** сохранён для перестройки
///   блока (`regenerate`) и тестов потокового парсера `GenUIStreamFeed`.
enum CloudChatGenUI {
    /// По умолчанию принудительный ~22k-токенный `text.format: json_schema` на каждый
    /// ответ выключен: OpenAI и Gemini отвечают быстрым потоковым Markdown и подгружают
    /// GenUI по требованию через Progressive Disclosure скилл (`load_ui_skill` + `render_ui`).
    static func isEnabled(for provider: CloudProvider) -> Bool {
        false
    }

    static let schemaName = "genui_answer"

    /// Заглушка в теле запроса: CloudJSON порядок ключей не хранит, а ответ
    /// идёт в порядке ключей схемы (text — раньше blocks). Схема вставляется
    /// готовой строкой вместо заглушки
    static let schemaPlaceholder = "__GENUI_SCHEMA__"

    /// text.format строгого ответа — с заглушкой вместо схемы
    static var textFormat: CloudJSON {
        ["type": "json_schema", "name": .string(schemaName), "strict": true, "schema": .string(schemaPlaceholder)]
    }

    /// Тело запроса с настоящей схемой на месте заглушки
    static func body(_ body: CloudJSON) -> Data {
        let text = String(data: body.data, encoding: .utf8) ?? "{}"
        return Data(text.replacingOccurrences(of: "\"\(schemaPlaceholder)\"", with: GenUIJSONSchema.openAIStrictString).utf8)
    }

    /// Системная инструкция для режима строгого JSON-конверта (`genUI = true`).
    static var system: String {
        """
        \(AgentIdentity.instructions)

        \(instructions)
        """
    }

    /// Технический контракт формата ответа (для режима строгого JSON-конверта и скилла).
    static var instructions: String {
        """
        Формат ответа — JSON по схеме ответа (version 1). Свободно выбирай то, что лучше подходит задаче: обычный текст (mode "text", blocks пустой), интерфейс (mode "ui") или текст с блоками (mode "mixed"). В text поддерживается простая разметка (**жирный**, списки, абзацы).
        Возможности блоков:
        - app_card — карточка документа из хранилища (id "d…" из описи): kind "fields" для полей документа (включай series_number и department_code, если просят реквизиты или все данные — карточка сама закроет их маской), kind "document" для показа самого файла/скана, kind "expiry" для срока.
        - Интерактивные виджеты: chart, table, metric, list, callout, form, slider, button (например, варианты с действием ask при неоднозначном вопросе). Для графиков, таблиц и метрик по хранилищу бери данные через source (documents, document_stats, amounts, expiring), а для калькуляторов — state + computed + slider/metric/chart.
        - «Карточки» (Wi-Fi, коды, адреса) — не документы, работай с ними через find_fact_cards, show_fact_card и propose_fact_card.
        - sources — id документов ("d…"), на которые опирается ответ (до 3), чтобы человек мог открыть источник в одно касание; пусто, если ответ не из документов.
        - followups — до 2–3 коротких уместных продолжений от лица пользователя (или пусто, если нечего предложить).
        \(GenUIJSONSchema.promptCatalog())
        """
    }

    // MARK: - Progressive Disclosure UI Skill (`load_ui_skill` + `render_ui`)

    /// Краткое описание навыка уровня 1 (включается в системный промпт — 2 строки).
    static let skillManifest = """
    Интерактивный интерфейс (`load_ui_skill` → `render_ui`): когда нагляднее показать интерактивный калькулятор, график, таблицу по хранилищу, форму сбора параметров или сводный дашборд, подгрузи спецификацию через `load_ui_skill` и собери виджет через `render_ui`. Для обычного поиска, фактов, разбора бланков и показа одного документа используй чистый Markdown и `show_cards`.
    """

    /// Справка уровня 2 по запрошенным темам (`calculator`, `charts_tables`, `form`, `dashboard`, `all`).
    static func skillDoc(topics: [String] = []) -> CloudJSON {
        let requested = Set(topics.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let all = requested.isEmpty || requested.contains("all")

        var sections: [String] = [
            """
            # Нативный GenUI DSL LocalDrive (`render_ui`)
            Передавай валидный JSON-объект в `spec_json` инструмента `render_ui`.
            Обязательные корневые поля: `version` (1), `mode` ("ui" или "mixed"), `text` (короткая подпись или ""), `state` (массив `{"name", "value"}`), `computed` (массив `{"name", "expr"}`), `blocks` (массив блоков с уникальными `id` вида `[a-z0-9_-]`), опционально `sources` (`["d12"]`) и `followups` (`["…"]`).
            Критичные правила:
            - В `render_ui` НЕ нужно дублировать длинный текст, который ты напишешь обычным ответом — оставь `text: ""` и `mode: "ui"`, если поясняешь словами рядом.
            - Данные о хранилище (счётчики, суммы, категории, сроки) бери ТОЛЬКО через `source` (`documents`, `document_stats`, `expiring`, `amounts`, `fields`) — приложение подставит живые точные данные с iPhone.
            - Все переменные, используемые в `{"expr": "…"}` и `bind`, должны быть объявлены в `state` или `computed` (иначе `metric` покажет «—»).
            - Серии, номера документов и коды подразделений в `text` и блоках писать запрещено — используй `app_card` или `show_cards`.
            - Если `render_ui` вернул `ok: false` и `issues`, поправь указанные поля и вызови `render_ui` повторно.
            """
        ]

        if all || requested.contains("charts_tables") || requested.contains("chart") || requested.contains("table") {
            sections.append("""
            ## Графики и таблицы по хранилищу (`chart`, `table`, `source`)
            Источники `source`:
            - `{"kind":"document_stats","group_by":"category|type|kind|folder|owner|month|year","metric":"count|amount_sum","currency":null}` → колонки `key`, `value`.
            - `{"kind":"documents","types":null,"categories":null,"folder_id":null,"owner":null,"query":null}` → колонки `title`, `type`, `category`, `folder`, `owner`, `document_date`, `valid_until`, `pages`.
            - `{"kind":"expiring","within_days":365}` → `title`, `owner`, `valid_until`, `days_left`.
            - `{"kind":"amounts","categories":null,"from":null,"to":null,"currency":null}` → `date`, `label`, `amount`, `currency`, `title`.
            Пример:
            {"version":1,"mode":"ui","text":"","state":[],"computed":[],"blocks":[{"id":"chart","type":"chart","kind":"bar","title":"Документы по категориям","x":{"key":"key","kind":"category"},"y":{"key":"value"},"source":{"kind":"document_stats","group_by":"category","metric":"count"}},{"id":"tbl","type":"table","columns":[{"key":"key","title":"Категория"},{"key":"value","title":"Шт."}],"source":{"kind":"document_stats","group_by":"category","metric":"count"}}]}
            """)
        }

        if all || requested.contains("calculator") || requested.contains("calc") {
            sections.append("""
            ## Интерактивный калькулятор (`state` + `computed` + `slider` + `metric` + `generate`)
            Обязательно объявляй входные параметры в `state` и формулы результата в `computed`. Функции выражений: `round`, `floor`, `ceil`, `abs`, `min`, `max`, `pow`, `sqrt`, `clamp`, `if(c,a,b)`, `today()`, `days_between(a,b)`, `years_between(a,b)`.
            Пример:
            {"version":1,"mode":"ui","text":"","state":[{"name":"amount","value":3000000},{"name":"rate","value":18},{"name":"years","value":20}],"computed":[{"name":"r","expr":"rate / 1200"},{"name":"n","expr":"years * 12"},{"name":"payment","expr":"amount * r / (1 - pow(1 + r, -n))"}],"blocks":[{"id":"amount","type":"slider","label":"Сумма","bind":"amount","min":100000,"max":30000000,"step":100000,"format":"money"},{"id":"rate","type":"slider","label":"Ставка, %","bind":"rate","min":1,"max":30,"step":0.5},{"id":"years","type":"slider","label":"Срок, лет","bind":"years","min":1,"max":30,"step":1},{"id":"payment","type":"metric","label":"Платёж в месяц","value":{"expr":"payment"},"format":"money"},{"id":"left","type":"chart","kind":"line","x":{"key":"year","kind":"number"},"y":{"key":"left","format":"money"},"generate":{"var":"year","from":0,"to":{"expr":"years"},"columns":[{"key":"left","expr":"max(0, amount * pow(1 + r, year * 12) - payment * (pow(1 + r, year * 12) - 1) / r)"}]}}]}
            """)
        }

        if all || requested.contains("form") {
            sections.append("""
            ## Интерактивная форма (`form`, `text_field`, `date_picker`, `checkbox`, `toggle`, `picker`)
            Поля ввода привязываются к переменным `state` через `bind`. `submit` без `action` (`"action": null`) отправит заполненные значения следующим сообщением чата.
            Пример:
            {"version":1,"mode":"ui","text":"","state":[{"name":"country","value":""},{"name":"start","value":"2026-12-01"},{"name":"kids","value":false}],"computed":[],"blocks":[{"id":"trip","type":"form","blocks":[{"id":"country","type":"text_field","label":"Страна","bind":"country"},{"id":"start","type":"date_picker","label":"Вылет","bind":"start"},{"id":"kids","type":"checkbox","label":"С детьми","bind":"kids"}],"submit":{"label":"Подобрать документы"}}]}
            """)
        }

        if all || requested.contains("dashboard") || requested.contains("summary") || requested.contains("layout") {
            sections.append("""
            ## Сводка, сравнения и компоновка (`metric`, `comparison`, `progress`, `callout`, `list`, `grid`, `stack`, `section`, `tabs`, `disclosure`, `app_card`)
            Пример сводки:
            {"version":1,"mode":"ui","text":"","state":[],"computed":[],"blocks":[{"id":"g","type":"grid","columns":2,"blocks":[{"id":"count","type":"metric","label":"Документов","source":{"kind":"documents"},"aggregate":{"op":"count"}},{"id":"soon","type":"metric","label":"Истекают за год","source":{"kind":"expiring","within_days":365},"aggregate":{"op":"count"}}]},{"id":"exp","type":"table","columns":[{"key":"title","title":"Документ"},{"key":"valid_until","title":"До","format":"date"}],"source":{"kind":"expiring","within_days":365}},{"id":"warn","type":"callout","text":"Проверьте сроки истекающих документов.","tone":"warning"}]}
            """)
        }

        sections.append(GenUIJSONSchema.promptCatalog())
        return [
            "topics": .array(requested.isEmpty ? ["all"] : requested.sorted().map { .string($0) }),
            "guide": .string(sections.joined(separator: "\n\n")),
        ]
    }

    /// Просьба перестроить один блок: его JSON и значения состояния. Ответ —
    /// документ, где в blocks один этот блок с тем же id
    static func regenerateRequest(block: JSONValue, instruction: String?, state: GenUIStateSnapshot) -> String {
        let json = (try? JSONEncoder().encode(block)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var lines = [
            "Перестрой блок интерфейса из прошлого ответа с учётом текущих значений.",
            "Блок: \(json)",
            "Значения: \(state.summary.isEmpty ? "нет" : state.summary)",
        ]
        if let instruction, !instruction.isEmpty { lines.append("Что изменить: \(instruction)") }
        lines.append("Ответь документом, где в blocks ровно один блок с тем же id; text — пусто.")
        return lines.joined(separator: "\n")
    }
}
