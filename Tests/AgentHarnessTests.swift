import PDFKit
import UIKit
import XCTest
@testable import LocalDrive

/// Проверки чистого агентного харнеса: AGENT.md, многостраничные PDF и текст вложений,
/// отсутствие навязанного «Куда положить эти файлы?», повторный просмотр вложений через
/// view_attachment/view_document, продолжение хода после propose_file_actions и передача
/// решений пользователя (Принять/Отклонить) в историю агента.
@MainActor
final class AgentHarnessTests: XCTestCase {
    private var root: URL!
    private var store: VaultStore!
    private var inbox: ChatAttachmentInbox!

    override func setUp() async throws {
        StubURLProtocol.reset()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentHarness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = VaultStore(rootURL: root.appendingPathComponent("Vault"))
        inbox = ChatAttachmentInbox(directory: root.appendingPathComponent("Inbox"))
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        inbox = nil
        store = nil
    }

    // MARK: - Хелперы

    private func cloudSession() -> (ChatSession, SearchService) {
        let suite = "AgentHarness-\(UUID().uuidString)"
        let service = "com.ilyaqa.LocalDrive.tests.\(UUID().uuidString)"
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suite)
            for name in [service, service + ".openai", service + ".gemini"] { Keychain.delete(service: name) }
        }
        let cloud = CloudRecognitionStore(defaults: UserDefaults(suiteName: suite)!, keychainService: service)
        cloud.setKey("k")
        cloud.setChatEnabled(true)
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil }, cloud: cloud)
        let session = ChatSession(search: search, cloudSession: StubURLProtocol.session(), inbox: inbox)
        session.useFiles(store)
        return (session, search)
    }

    private func finish(_ session: ChatSession) async throws {
        for _ in 0..<500 where session.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.isAnswering)
    }

    private func body(_ index: Int) throws -> CloudJSON {
        try XCTUnwrap(CloudJSON.parse(XCTUnwrap(StubURLProtocol.requests[index].httpBody)))
    }

    private func makePDF(pages: [String]) throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { ctx in
            for text in pages {
                ctx.beginPage()
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 22),
                    .foregroundColor: UIColor.black,
                ]
                (text as NSString).draw(in: CGRect(x: 40, y: 40, width: 500, height: 700), withAttributes: attrs)
            }
        }
    }

    private func makePNG() throws -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180))
        return renderer.pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 20, y: 20, width: 100, height: 30))
        }
    }

    private static func sse(_ events: [CloudJSON]) -> StubURLProtocol.Reply {
        let raw = events.map { "event: \($0["type"]?.string ?? "")\ndata: " + String(data: $0.data, encoding: .utf8)! + "\n\n" }.joined()
        return StubURLProtocol.Reply(status: 200, body: Data(raw.utf8), headers: ["Content-Type": "text/event-stream"])
    }

    private static func textReply(_ text: String) -> StubURLProtocol.Reply {
        let msg: CloudJSON = ["id": "msg_1", "type": "message", "role": "assistant", "status": "completed",
                              "content": [["type": "output_text", "text": .string(text), "annotations": []]]]
        return sse([
            ["type": "response.output_text.delta", "item_id": "msg_1", "output_index": 0, "content_index": 0, "delta": .string(text)],
            ["type": "response.output_item.done", "output_index": 0, "item": msg],
            ["type": "response.completed", "response": ["id": "resp_1", "status": "completed", "output": [msg]]],
        ])
    }

    private static func genUIReply(_ text: String) -> StubURLProtocol.Reply {
        let json = String(data: (["version": 1, "mode": "text", "text": .string(text), "state": [], "computed": [], "blocks": [], "sources": [], "followups": []] as CloudJSON).data, encoding: .utf8)!
        let msg: CloudJSON = ["id": "msg_1", "type": "message", "role": "assistant", "status": "completed",
                              "content": [["type": "output_text", "text": .string(json), "annotations": []]]]
        return sse([
            ["type": "response.output_text.delta", "item_id": "msg_1", "output_index": 0, "content_index": 0, "delta": .string(json)],
            ["type": "response.output_item.done", "output_index": 0, "item": msg],
            ["type": "response.completed", "response": ["id": "resp_1", "status": "completed", "output": [msg]]],
        ])
    }

    private static func toolCall(_ name: String, _ args: CloudJSON, callID: String = "call_1") -> StubURLProtocol.Reply {
        let rawArgs = String(data: args.data, encoding: .utf8) ?? "{}"
        let call: CloudJSON = ["id": .string("fc_\(callID)"), "type": "function_call", "status": "completed", "call_id": .string(callID),
                               "name": .string(name), "arguments": .string(rawArgs)]
        return sse([
            ["type": "response.output_item.done", "output_index": 0, "item": call],
            ["type": "response.completed", "response": ["id": "resp_c", "status": "completed", "output": [call]]],
        ])
    }

    private func attach(_ data: Data, named name: String) async throws -> ChatAttachment {
        let added = await inbox.add(data: data, named: name)
        return try XCTUnwrap(added)
    }

    // MARK: - AGENT.md

    func testAgentMDIsBundledAndClean() throws {
        XCTAssertNotNil(AgentIdentity.resourceURL, "AGENT.md должен попадать ресурсом в бандл")
        XCTAssertTrue(AgentIdentity.instructions.contains("LocalDrive"))
        XCTAssertTrue(CloudChatGenUI.system.hasPrefix(AgentIdentity.instructions))
        XCTAssertTrue(CloudChatPrompt.system.hasPrefix(AgentIdentity.instructions))
        // Никаких старых принудительных шаблонов и приказа «всегда предлагай папку»
        XCTAssertFalse(CloudChatGenUI.system.contains("Предлагай, в какую папку их положить"))
        XCTAssertFalse(CloudChatGenUI.system.contains("Правило 1:"))
        XCTAssertFalse(CloudChatPrompt.system.contains("коротко: одна-три фразы"))
    }

    // MARK: - Вложения без навязанного промпта и многостраничный PDF

    func testEmptyCaptionWithAttachmentsDoesNotInjectPlacementQuestion() async throws {
        let (session, _) = cloudSession()
        let png = try makePNG()
        let item = try await attach(png, named: "Фото.png")

        StubURLProtocol.reset([Self.textReply("Вижу бланк, подскажу поля для заполнения.")])
        session.send("", attaching: [item])
        try await finish(session)

        let req = try body(0)
        let userTurn = try XCTUnwrap(req["input"]?.array?.last { $0["role"]?.string == "user" })
        let content = try XCTUnwrap(userTurn["content"]?.array)
        let text = content.first { $0["type"]?.string == "input_text" }?["text"]?.string ?? ""
        XCTAssertFalse(text.contains("Куда положить эти файлы?"), "приложение не должно дописывать выдуманный вопрос за пользователя")
        XCTAssertTrue(text.contains("\(item.id) — «Фото.png»"), text)
        let images = content.filter { $0["type"]?.string == "input_image" }
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?["detail"]?.string, "original", "для чтения бланков используется detail: original")
        XCTAssertTrue(images.first?["image_url"]?.string?.hasPrefix("data:image/jpeg;base64,") == true)
    }

    func testMultiPagePDFAttachmentSendsAllPagesAndExtractedText() async throws {
        let (session, _) = cloudSession()
        let pdf = try makePDF(pages: [
            "ЗАЯВЛЕНИЕ — Титульная страница",
            "Страница 2: ФИО ребёнка и родителя",
            "Страница 3: Даты отсутствия и подпись",
        ])
        let item = try await attach(pdf, named: "Бланк_заявления.pdf")

        StubURLProtocol.reset([Self.textReply("Прочитал все три страницы бланка.")])
        session.send("Мне надо заполнить ребенок тася мама ольга", attaching: [item])
        try await finish(session)

        let req = try body(0)
        let userTurn = try XCTUnwrap(req["input"]?.array?.last { $0["role"]?.string == "user" })
        let content = try XCTUnwrap(userTurn["content"]?.array)
        let images = content.filter { $0["type"]?.string == "input_image" }
        XCTAssertEqual(images.count, 3, "модель должна получить все 3 страницы PDF, а не только первую")
        // Перед каждым кадром стоит текстовая метка файла и страницы
        let labels = content.compactMap { $0["type"]?.string == "input_text" ? $0["text"]?.string : nil }
        XCTAssertTrue(labels.contains { $0.contains("стр. 1/3") })
        XCTAssertTrue(labels.contains { $0.contains("стр. 3/3") })
        let text = content.first { $0["type"]?.string == "input_text" }?["text"]?.string ?? ""
        XCTAssertTrue(text.contains("(3 стр.)"), text)
        XCTAssertTrue(text.contains("Титульная страница"), "текст 1-й страницы извлечён")
        XCTAssertTrue(text.contains("Даты отсутствия"), "текст 3-й страницы извлечён")
    }

    // MARK: - Append-only история и повторный просмотр вложения (view_attachment / view_document("a1"))

    func testAgentCanReopenAttachmentOnLaterTurnViaViewAttachmentAndViewDocument() async throws {
        let (session, _) = cloudSession()
        let pdf = try makePDF(pages: ["Бланк заявления страница 1", "Бланк заявления страница 2"])
        let item = try await attach(pdf, named: "Бланк.pdf")

        // Ход 1: отправляем бланк
        StubURLProtocol.reset([Self.textReply("Принял бланк.")])
        session.send("вот бланк", attaching: [item])
        try await finish(session)

        // Ход 2: префикс строго append-only — ранее отправленные кадры не вырезаются,
        // а агент при желании всё равно может полистать страницы через view_attachment
        StubURLProtocol.reset([
            Self.toolCall("view_attachment", ["id": .string(item.id), "pages": .null, "char_offset": .null], callID: "call_va"),
            Self.textReply("Вот какие поля нужно заполнить."),
        ])
        session.send("Прочитай и дай заполнить чем")
        try await finish(session)

        let firstTurn2JSON = try body(0)
        let firstTurn2Images = (firstTurn2JSON["input"]?.array ?? [])
            .flatMap { $0["content"]?.array ?? [] }
            .filter { $0["type"]?.string == "input_image" }
        XCTAssertEqual(firstTurn2Images.count, 2, "append-only префикс не мутирует отправленные ранее картинки")

        // Во втором запросе 2-го хода инструмент вернул картинки обеих страниц и текст
        let secondOfTurn2 = try body(1)
        let toolOutput = try XCTUnwrap(secondOfTurn2["input"]?.array?.last { $0["type"]?.string == "function_call_output" }?["output"]?.array)
        let returnedImages = toolOutput.filter { $0["type"]?.string == "input_image" }
        XCTAssertEqual(returnedImages.count, 2, "view_attachment должен вернуть страницы вложения картинками")
        let returnedText = toolOutput.first { $0["type"]?.string == "input_text" }?["text"]?.string ?? ""
        let parsedTool = try XCTUnwrap(CloudJSON.parse(Data(returnedText.utf8)))
        let extracted = parsedTool["text"]?.string ?? ""
        XCTAssertTrue(extracted.contains("заявления страница 1") && extracted.contains("заявления страница 2"), "ожидали текст PDF, пришло: \(returnedText)")

        // Также проверяем, что view_document("a1") прозрачно открывает вложение
        StubURLProtocol.reset([
            Self.toolCall("view_document", ["id": .string(item.id), "pages": [2]], callID: "call_vd"),
            Self.textReply("На второй странице — подпись."),
        ])
        session.send("Посмотри на док")
        try await finish(session)

        let delegatedOutput = try XCTUnwrap(body(1)["input"]?.array?.last { $0["type"]?.string == "function_call_output" }?["output"]?.array)
        XCTAssertEqual(delegatedOutput.filter { $0["type"]?.string == "input_image" }.count, 1)
    }

    // MARK: - propose_file_actions не обрывает ход, а «Отклонить» видно агенту как developer-событие

    func testProposeFileActionsLetsAgentFinishTurnAndRecordsDecline() async throws {
        let (session, _) = cloudSession()
        store.createFolder(name: "Документы", icon: "folder.fill", color: "indigo")
        let folder = try XCTUnwrap(store.folders.last)
        let png = try makePNG()
        let item = try await attach(png, named: "Скан.png")

        StubURLProtocol.reset([
            Self.toolCall("propose_file_actions", [
                "summary": "Сохранить скан в Документы",
                "actions": [["action": "save_attachment", "attachment_id": .string(item.id), "folder_id": .string(folder.id.uuidString)]],
            ], callID: "call_prop"),
            Self.textReply("Подготовил карточку сохранения, а заодно разобрал поля бланка."),
        ])
        session.send("разбери и сохрани", attaching: [item])
        try await finish(session)

        XCTAssertEqual(StubURLProtocol.requests.count, 2, "после propose_file_actions агент продолжает ход и пишет ответ")
        let answer = try XCTUnwrap(session.messages.last)
        XCTAssertEqual(answer.text, "Подготовил карточку сохранения, а заодно разобрал поля бланка.")
        XCTAssertEqual(answer.cards.count, 1, "карточка предложения сохранилась вместе с текстом ответа")

        // Пользователь отклонил карточку — агент видит это в следующем запросе как developer-событие
        session.recordProposalDecision("Действие пользователя: отклонил предложение «Сохранить скан в Документы» — ничего не изменилось", kind: "file_declined")
        StubURLProtocol.reset([Self.textReply("Хорошо, сохранять не будем.")])
        session.send("не надо сохранять, только прочитай")
        try await finish(session)

        let nextJSON = try body(0)
        let devEvent = (nextJSON["input"]?.array ?? []).first {
            $0["role"]?.string == "developer" && ($0["content"]?.string?.contains("отклонил предложение") == true)
        }
        XCTAssertNotNil(devEvent, "решение по карточке должно передаваться developer-сообщением, а не от имени user")
    }

    // MARK: - Облачный чат не перехватывается локальными правилами (в т.ч. ownerAnswer)

    func testCloudModeIsNotHijackedByLocalFileCommandOrAttachmentAnswer() async throws {
        let (session, _) = cloudSession()
        store.createFolder(name: "Семья", icon: "folder.fill", color: "indigo")
        let png = try makePNG()
        let item = try await attach(png, named: "бланк.png")

        StubURLProtocol.reset([Self.textReply("Понял, сначала помогу заполнить, потом решим с папкой.")])
        session.send("положи в семью после того как проверишь", attaching: [item])
        try await finish(session)

        XCTAssertEqual(StubURLProtocol.requests.count, 1, "в облачном режиме команды не перехватываются локальным ChatFileCommand")
        XCTAssertEqual(session.messages.last?.text, "Понял, сначала помогу заполнить, потом решим с папкой.")
    }

    func testCloudModeOwnerIntroductionGoesToAgentWithProposeSetOwner() async throws {
        let (session, search) = cloudSession()
        store.createFolder(name: "Паспорта", icon: "folder.fill", color: "indigo")
        let folder = try XCTUnwrap(store.folders.last)
        store.importData(Data("ПАСПОРТ\nФамилия САВИН\nИмя ИЛЬЯ\nОтчество АНДРЕЕВИЧ\nPNRUSSAVIN<<IL98<ANDREEVI3<<<<<<<<<<<<<<<<<<\n4601234561RUS9001011M<<<<<<<1100620770120<34".utf8),
                         preferredName: "паспорт.txt", to: folder)
        search.reconcile()
        await search.waitUntilIdle()

        StubURLProtocol.reset([
            Self.toolCall("propose_set_owner", ["full_name": "Савин Илья Андреевич"], callID: "call_owner"),
            Self.textReply("Приятно познакомиться! Предложил запомнить вас как владельца."),
        ])
        session.send("Я Илья, помоги проверить документы")
        try await finish(session)

        XCTAssertEqual(StubURLProtocol.requests.count, 2, "в облачном режиме «Я Илья…» идёт агенту, а не перехватывается ownerAnswer")
        XCTAssertEqual(session.messages.last?.ownerSuggestion?.name, "Савин И. А.")
    }

    // MARK: - P0/P1 регрессии OpenAI Responses API и качества контекста

    func testAppendOnlyPrefixFreezesDeveloperAndAppendsVaultDelta() async throws {
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        let engine = CloudChatEngine(
            configuration: .init(provider: .openAI, baseURL: CloudProvider.openAI.defaultBaseURL, apiKey: "k", model: .luna, reasoning: .auto),
            search: search, session: StubURLProtocol.session(), sleep: { _ in }
        )
        engine.documentIndex = "d1 · passport_ru · Паспорт · Савин И. А. · Паспорта"
        StubURLProtocol.reset([Self.textReply("Понял."), Self.textReply("Вижу новый документ d2.")])

        _ = try await engine.respond(to: "привет")
        engine.documentIndex += "\nd2 · other · Налоги 2026 · — · Работа"
        _ = try await engine.respond(to: "а что нового?")

        let firstDev = try body(0)["input"]?.array?.first
        let secondDev = try body(1)["input"]?.array?.first
        XCTAssertEqual(firstDev, secondDev, "developer[0] обязан оставаться неизменным для кэша и сохранности reasoning")
        let delta = (try body(1)["input"]?.array ?? []).dropFirst().first {
            $0["role"]?.string == "developer" && ($0["content"]?.string?.contains("Налоги 2026") == true)
        }
        XCTAssertNotNil(delta, "изменение описи дописывается append-only developer-дельтой в конец истории")
    }

    func testEmptyAnswerNudgeResetsGenUIStreamFeedAndDeliversSecondJSON() async throws {
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        let engine = CloudChatEngine(
            configuration: .init(provider: .openAI, baseURL: CloudProvider.openAI.defaultBaseURL, apiKey: "k", model: .luna, reasoning: .auto),
            search: search, session: StubURLProtocol.session(), sleep: { _ in }
        )
        engine.genUI = true
        StubURLProtocol.reset([
            Self.genUIReply(""),
            Self.genUIReply("Готовый ответ после nudge"),
        ])

        var feed = GenUIStreamFeed()
        var newResponses = 0
        let reply = try await engine.respond(to: "тест") { event in
            switch event {
            case .newResponse:
                newResponses += 1
                feed = GenUIStreamFeed()
            case .answerDelta(let delta):
                feed.feed(delta)
            default:
                break
            }
        }
        feed.finish()
        XCTAssertEqual(newResponses, 1, "nudge должен присылать событие .newResponse для сброса закрытого GenUIStreamParser")
        XCTAssertEqual(feed.model.text, "Готовый ответ после nudge")
        XCTAssertTrue(reply.text.contains("Готовый ответ после nudge"))
    }

    func testIncompleteRefusalAndMalformedToolCallAreHandledCleanly() async throws {
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        let engine = CloudChatEngine(
            configuration: .init(provider: .openAI, baseURL: CloudProvider.openAI.defaultBaseURL, apiKey: "k", model: .luna, reasoning: .auto),
            search: search, session: StubURLProtocol.session(), sleep: { _ in }
        )

        // 1. Refusal не вызывает emptyAnswerNudge даже на английском
        let refusalMsg: CloudJSON = ["id": "msg_r", "type": "message", "role": "assistant", "status": "completed",
                                     "content": [["type": "refusal", "refusal": "I cannot comply."]]]
        StubURLProtocol.reset([Self.sse([
            ["type": "response.refusal.delta", "delta": "I cannot comply."],
            ["type": "response.output_item.done", "output_index": 0, "item": refusalMsg],
            ["type": "response.completed", "response": ["id": "resp_r", "status": "completed", "output": [refusalMsg]]],
        ])])
        let refused = try await engine.respond(to: "запрос")
        XCTAssertTrue(refused.isRefusal)
        XCTAssertEqual(refused.text, "I cannot comply.")
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "на refusal повторный nudge не запускается")

        // 2. response.incomplete с незавершённым function_call НЕ исполняет инструмент
        let brokenCall: CloudJSON = ["id": "fc_bad", "type": "function_call", "status": "incomplete",
                                     "call_id": "call_bad", "name": "list_folders", "arguments": "{broken"]
        StubURLProtocol.reset([Self.sse([
            ["type": "response.output_text.delta", "delta": "Часть ответа"],
            ["type": "response.output_item.done", "output_index": 0, "item": brokenCall],
            ["type": "response.incomplete", "response": [
                "id": "resp_inc", "status": "incomplete",
                "incomplete_details": ["reason": "max_output_tokens"],
                "output": [brokenCall],
            ]],
        ])])
        let incomplete = try await engine.respond(to: "длинный запрос")
        XCTAssertEqual(incomplete.incompleteReason, "max_output_tokens")
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "битый/незавершённый tool call при incomplete не исполняется")
    }

    func testTransient503RetriesAndQuota429DoesNotRetry() async throws {
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        let engine = CloudChatEngine(
            configuration: .init(provider: .openAI, baseURL: CloudProvider.openAI.defaultBaseURL, apiKey: "k", model: .luna, reasoning: .auto),
            search: search, session: StubURLProtocol.session(), sleep: { _ in }
        )
        StubURLProtocol.reset([
            StubURLProtocol.Reply(status: 503, body: Data(#"{"error":{"code":"server_is_overloaded","message":"busy"}}"#.utf8), headers: ["Retry-After": "1"]),
            Self.textReply("Успешно после повтора."),
        ])
        let ok = try await engine.respond(to: "привет")
        XCTAssertEqual(ok.text, "Успешно после повтора.")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)

        // Нехватка баланса (insufficient_quota) не должна повторяться
        StubURLProtocol.reset([
            StubURLProtocol.Reply(status: 429, body: Data(#"{"error":{"code":"insufficient_quota","message":"You exceeded your current quota"}}"#.utf8)),
        ])
        do {
            _ = try await engine.respond(to: "ещё")
            XCTFail("ждали quotaExceeded")
        } catch {
            XCTAssertEqual(error as? CloudFailure, .quotaExceeded)
            XCTAssertEqual(StubURLProtocol.requests.count, 1, "ошибка квоты не повторяется")
        }
    }

    func testRecordDecisionDuringStreamingIsNotLost() async throws {
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        let engine = CloudChatEngine(
            configuration: .init(provider: .openAI, baseURL: CloudProvider.openAI.defaultBaseURL, apiKey: "k", model: .luna, reasoning: .auto),
            search: search, session: StubURLProtocol.session(), sleep: { _ in }
        )
        StubURLProtocol.reset([Self.textReply("Ответ 1"), Self.textReply("Ответ 2")])
        _ = try await engine.respond(to: "вопрос 1") { event in
            if case .text = event {
                // Имитируем нажатие «Принять» на карточке ПРЯМО во время стрима
                engine.recordDecision("Пользователь принял сохранение файла в Паспорта")
            }
        }
        _ = try await engine.respond(to: "вопрос 2")
        let raw = String(data: try XCTUnwrap(StubURLProtocol.requests[1].httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(raw.contains("Пользователь принял сохранение файла в Паспорта"), "решение во время стрима не должно затираться в finish()")
    }

    func testMultiPageGetDocumentPaginationAndSmartNumberMasking() async throws {
        // 1. Умная маска сохраняет годы и даты, но закрывает номера и коды подразделений
        XCTAssertEqual(SearchService.withoutNumbers("Налоги 2025 и 2026 от 01.03.2025"), "Налоги 2025 и 2026 от 01.03.2025")
        XCTAssertEqual(SearchService.withoutNumbers("Договор № 1234567 код 770-001"), "Договор № … код …")

        // 2. get_document читает ВСЕ страницы PDF (не только 1-ю!) и возвращает метаданные полей и пагинацию
        store.createFolder(name: "Договоры", icon: "folder.fill", color: "indigo")
        let folder = try XCTUnwrap(store.folders.last)
        let page1Words = Array(repeating: "условие договора аренды жилья ", count: 35).joined()
        let pdf = try makePDF(pages: [
            "ДОГОВОР АРЕНДЫ — страница 1. " + page1Words,
            "СЕКРЕТНОЕ УСЛОВИЕ НА ВТОРОЙ СТРАНИЦЕ: депозит возвращается за 5 дней.",
        ])
        store.importData(pdf, preferredName: "Договор 2026.pdf", to: folder)
        let search = SearchService(store: store, databaseURL: nil, pageImage: { _ in nil })
        search.reconcile()
        await search.waitUntilIdle()
        let docs = await search.documents(ofTypes: DocumentType.allCases)
        let doc = try XCTUnwrap(docs.first)

        let tools = CloudChatTools(search: search, proposals: nil)
        var cards: [ChatCard] = []
        let page2 = await tools.run("get_document", arguments: ["id": .string("d\(doc.id)"), "page_from": 2, "page_to": 2], cards: &cards)
        XCTAssertEqual(page2["pages_total"]?.int, 2)
        XCTAssertTrue(page2["text"]?.string?.contains("депозит возвращается за 5 дней") == true, "get_document обязан видеть 2-ю страницу: \(page2)")

        // Проверяем пагинацию по char_offset
        let chunk1 = await tools.run("get_document", arguments: ["id": .string("d\(doc.id)"), "max_chars": 400], cards: &cards)
        XCTAssertEqual(chunk1["text_truncated"]?.bool, true)
        let nextOffset = try XCTUnwrap(chunk1["next_char_offset"]?.int)
        let chunk2 = await tools.run("get_document", arguments: ["id": .string("d\(doc.id)"), "char_offset": .number(Double(nextOffset)), "max_chars": 2000], cards: &cards)
        XCTAssertTrue(chunk2["text"]?.string?.contains("депозит возвращается за 5 дней") == true, "пагинация по char_offset должна дочитывать хвост")
    }
}
