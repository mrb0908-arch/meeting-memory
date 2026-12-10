import XCTest
@testable import MeetingMemoryKit

final class AnthropicParsingTests: XCTestCase {
    private func response(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func testTextBlocksAreJoined() throws {
        let data = try response([
            "stop_reason": "end_turn",
            "content": [["type": "text", "text": "{\"found\":"], ["type": "text", "text": " true}"]],
        ])
        XCTAssertEqual(String(decoding: try AnthropicClient.parseMessagesResponse(data: data, status: 200), as: UTF8.self), "{\"found\": true}")
    }

    func testStopReasonsAndStatusCodesBecomeErrors() throws {
        XCTAssertThrowsError(try AnthropicClient.parseMessagesResponse(data: try response(["stop_reason": "refusal", "content": []]), status: 200)) {
            XCTAssertEqual($0 as? LLMError, .refused)
        }
        XCTAssertThrowsError(try AnthropicClient.parseMessagesResponse(data: try response(["stop_reason": "max_tokens", "content": [["type": "text", "text": "{"]]]), status: 200)) {
            XCTAssertEqual($0 as? LLMError, .truncated)
        }
        XCTAssertThrowsError(try AnthropicClient.parseMessagesResponse(data: Data(), status: 401)) {
            XCTAssertEqual($0 as? LLMError, .invalidKey)
        }
        let overloaded = try response(["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])
        XCTAssertThrowsError(try AnthropicClient.parseMessagesResponse(data: overloaded, status: 529)) {
            XCTAssertEqual($0 as? LLMError, .http(529, "Overloaded"))
        }
        XCTAssertThrowsError(try AnthropicClient.parseMessagesResponse(data: try response(["stop_reason": "end_turn", "content": []]), status: 200)) {
            XCTAssertEqual($0 as? LLMError, .emptyResponse)
        }
    }

    func testRequestBodyUsesStructuredOutput() throws {
        let client = AnthropicClient(configuration: AnthropicConfiguration(apiKey: "sk-ant-test-0000000000000000"))
        let body = try client.messagesBody(system: "sys", user: "hello", schema: ["type": "object"])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(object["max_tokens"] as? Int, 16_000)
        let output = try XCTUnwrap(object["output_config"] as? [String: Any])
        XCTAssertEqual(output["effort"] as? String, "medium")
        XCTAssertEqual((output["format"] as? [String: Any])?["type"] as? String, "json_schema")
        XCTAssertNil(object["temperature"])
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("sk-ant-test"), "The key is sent as a header, never in the body")
    }

    func testKeyShapeCheck() {
        XCTAssertTrue(AnthropicClient.isPlausibleKey("sk-ant-api03-abcdefghijklmnopqrstuvwxyz"))
        XCTAssertFalse(AnthropicClient.isPlausibleKey("sk-proj-abcdefghijklmnopqrstuvwxyz"))
        XCTAssertFalse(AnthropicClient.isPlausibleKey("sk-ant-short"))
        XCTAssertFalse(AnthropicClient.isPlausibleKey(""))
    }

    func testInsightsResponseMapsOwnersAndDates() throws {
        let json = """
        {"summary":"Launch moves to March 3.","key_points":[{"text":"Launch moves","timestamp_seconds":42}],
         "topics":["Launch","Pricing",""],"decisions":[{"text":"Launch on March 3","timestamp_seconds":42}],
         "action_items":[
           {"task":"update the press kit","owner":"Jordan","due_phrase":"by Friday","due_date":null,"timestamp_seconds":47},
           {"task":"write the onboarding checklist","owner":"Priya","due_phrase":"next Tuesday","due_date":"2026-12-15","timestamp_seconds":52},
           {"task":"  ","owner":null,"due_phrase":null,"due_date":null,"timestamp_seconds":5},
           {"task":"review the ad budget","owner":"","due_phrase":null,"due_date":null,"timestamp_seconds":9999}
         ]}
        """
        let transcript = Fixtures.sampleTranscript()
        let insights = try ClaudeInsightsGenerator.insights(from: Data(json.utf8), transcript: transcript, calendar: Fixtures.calendar)
        XCTAssertEqual(insights.origin, .claude)
        XCTAssertEqual(insights.topics, ["Launch", "Pricing"])
        XCTAssertEqual(insights.actionItems.count, 3, "Blank tasks are dropped")
        XCTAssertEqual(insights.actionItems[0].text, "Update the press kit")
        XCTAssertEqual(insights.actionItems[0].ownerSpeakerKey, "S2")
        XCTAssertEqual(Fixtures.day(insights.actionItems[0].dueDate), "2026-12-11", "A spoken phrase is resolved on-device")
        XCTAssertEqual(Fixtures.day(insights.actionItems[1].dueDate), "2026-12-15")
        XCTAssertNil(insights.actionItems[2].owner, "Empty owners become nil")
        XCTAssertLessThanOrEqual(insights.actionItems[2].timestamp, 9999)
    }

    func testMalformedInsightsAreADecodingError() {
        XCTAssertThrowsError(try ClaudeInsightsGenerator.insights(from: Data("{\"summary\": 3}".utf8), transcript: Fixtures.sampleTranscript(), calendar: Fixtures.calendar)) { error in
            guard case LLMError.decoding = error else { return XCTFail("Expected decoding error, got \(error)") }
        }
    }

    func testCitationMappingIgnoresUnknownIDs() {
        let meetingID = UUID()
        let evidence = [
            Evidence(id: "E1", meetingID: meetingID, meetingTitle: "Sync", meetingDate: Fixtures.wednesday, timestamp: 42, segmentID: 7, speakerName: "Alex", text: "We decided.", context: "Alex: We decided."),
        ]
        let claims = AskEngine.cite([
            RemoteClaim(text: "Decided.", evidenceIDs: ["e1"]),
            RemoteClaim(text: "Made up.", evidenceIDs: ["E7"]),
            RemoteClaim(text: "   ", evidenceIDs: ["E1"]),
        ], evidence: evidence)
        XCTAssertEqual(claims.map(\.text), ["Decided."])
        XCTAssertEqual(claims.first?.citations.first?.timestamp, 42)
        XCTAssertEqual(claims.first?.citations.first?.segmentID, 7)
    }

    func testAnswerPromptNumbersTheExcerpts() {
        let evidence = [
            Evidence(id: "E1", meetingID: UUID(), meetingTitle: "Sync", meetingDate: Fixtures.wednesday, timestamp: 75, segmentID: 1, speakerName: "Alex", text: "x", context: "Alex: x"),
        ]
        let prompt = ClaudeAnswerGenerator.prompt(question: "When?", evidence: evidence)
        XCTAssertTrue(prompt.contains("Question: When?"))
        XCTAssertTrue(prompt.contains("[E1] \"Sync\""))
        XCTAssertTrue(prompt.contains("at 1:15, Alex: Alex: x"))
    }
}
