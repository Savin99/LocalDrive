import XCTest
@testable import LocalDrive

// OpenAI отклонил схему Generative UI целиком: 400 invalid_json_schema «Invalid
// schema for response_format 'genui_answer'» (живой запрос 13.10.2026). Причина —
// необязательные массивы в виде {"type": ["array", "null"]}: та же схема с anyOf
// принимается. Чат при этом писал «Облако недоступно», и причина терялась
@MainActor
final class OpenAIStrictSchemaTests: XCTestCase {
    func testNullableArraysUseAnyOf() throws {
        let schema = try JSONSerialization.jsonObject(with: Data(GenUIJSONSchema.openAIStrictString.utf8))
        var offenders: [String] = []
        func walk(_ node: Any, _ path: String) {
            if let object = node as? [String: Any] {
                if let types = object["type"] as? [String], types.contains("null"), types.contains("array") || types.contains("object") {
                    offenders.append(path)
                }
                for (key, value) in object { walk(value, path + "/" + key) }
            } else if let array = node as? [Any] {
                for (index, value) in array.enumerated() { walk(value, path + "[\(index)]") }
            }
        }
        walk(schema, "#")
        XCTAssertEqual(offenders, [], "необязательный массив или объект — только через anyOf с null")
    }

    func testBadRequestCarriesServerText() {
        let body = Data(#"{"error": {"message": "Invalid schema for response_format 'genui_answer'. Please ensure it is a valid JSON Schema.", "code": "invalid_json_schema"}}"#.utf8)
        let failure = CloudResponseParser.failure(status: 400, data: body)
        guard case .rejected(let text)? = failure else { return XCTFail("ждали rejected, пришло \(String(describing: failure))") }
        XCTAssertTrue(text.hasPrefix("Invalid schema for response_format"))
        XCTAssertTrue(ChatSession.notice(for: failure!).hasPrefix("Облако отклонило запрос: Invalid schema"))
        XCTAssertFalse(failure!.pausesQueue, "отказ в одном запросе не останавливает распознавание")
    }

    func testAllOpenAIToolSchemasUseAnyOfForNullableEnumsArraysAndObjects() throws {
        let tools = try XCTUnwrap(OpenAIChatDialect.tools.array)
        XCTAssertFalse(tools.isEmpty)
        var offenders: [String] = []

        func walk(_ node: CloudJSON, _ path: String) {
            if let obj = node.object {
                if let types = obj["type"]?.array?.compactMap(\.string), types.contains("null") {
                    if types.contains("array") || types.contains("object") {
                        offenders.append("nullable array/object union at \(path)")
                    }
                    if obj["enum"] != nil {
                        offenders.append("nullable enum without anyOf at \(path)")
                    }
                }
                for (key, value) in obj {
                    walk(value, "\(path)/\(key)")
                }
            } else if let arr = node.array {
                for (index, value) in arr.enumerated() {
                    walk(value, "\(path)[\(index)]")
                }
            }
        }

        for tool in tools {
            let name = tool["name"]?.string ?? "?"
            walk(try XCTUnwrap(tool["parameters"]), name)
        }
        XCTAssertEqual(offenders, [], "все опциональные enum/array/object в инструментах должны идти через anyOf с null")

        // Явно проверяем list_documents.type: раньше он был {"type":["string","null"],"enum":[...]} без null в enum
        let listDocs = try XCTUnwrap(tools.first { $0["name"]?.string == "list_documents" }?["parameters"])
        let typeProp = try XCTUnwrap(listDocs["properties"]?["type"])
        let branches = try XCTUnwrap(typeProp["anyOf"]?.array, "list_documents.type должен использовать anyOf")
        XCTAssertTrue(branches.contains { $0["type"]?.string == "null" })
        XCTAssertTrue(branches.contains { $0["type"]?.string == "string" && $0["enum"] != nil })
    }

    func testRejectedSchemaFallsBackToPlainAnswer() throws {
        let body = Data(#"{"error": {"message": "Invalid schema for response_format 'genui_answer'. Please ensure it is a valid JSON Schema.", "param": "text.format.schema", "code": "invalid_json_schema"}}"#.utf8)
        let relaxed = try XCTUnwrap(OpenAIChatDialect().relaxing(CloudChatOptions(), status: 400, body: body))
        XCTAssertFalse(relaxed.genUI)
        XCTAssertTrue(relaxed.summaries && relaxed.fastTier && relaxed.configurationUpdates, "прочее не трогаем")
    }
}
