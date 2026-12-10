import Foundation

public enum LLMError: Error, LocalizedError, Equatable {
    case missingKey
    case invalidKey
    case http(Int, String)
    case refused
    case truncated
    case emptyResponse
    case decoding(String)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey: return "no API key is set"
        case .invalidKey: return "the API key was not accepted"
        case .http(let status, let message): return "Claude returned an error (\(status)): \(message)"
        case .refused: return "Claude declined this request"
        case .truncated: return "the response was cut off"
        case .emptyResponse: return "the response was empty"
        case .decoding(let detail): return "the response could not be read (\(detail))"
        case .network(let detail): return "network problem: \(detail)"
        }
    }
}

public struct AnthropicConfiguration: Sendable {
    public var apiKey: String
    public var model: String
    public var endpoint: URL
    public var apiVersion: String
    public var effort: String
    public var maxTokens: Int
    public var timeout: TimeInterval

    public init(
        apiKey: String,
        model: String = "claude-opus-5-5",
        endpoint: URL = URL(string: "https://api.anthropic.com/v1")!,
        apiVersion: String = "2026-10-21",
        effort: String = "medium",
        maxTokens: Int = 16_000,
        timeout: TimeInterval = 300
    ) {
        self.apiKey = apiKey
        self.model = model
        self.endpoint = endpoint
        self.apiVersion = apiVersion
        self.effort = effort
        self.maxTokens = maxTokens
        self.timeout = timeout
    }
}

/// Minimal Claude Messages API client (raw HTTPS; Swift has no official Anthropic SDK).
/// Only transcript text is ever sent, and only when the user has added a key.
public final class AnthropicClient: @unchecked Sendable {
    public let configuration: AnthropicConfiguration
    private let session: URLSession

    public init(configuration: AnthropicConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    /// Anthropic keys look like `sk-ant-…`.
    public static func isPlausibleKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("sk-ant-") && trimmed.count >= 24 && !trimmed.contains(" ")
    }

    private func request(path: String, method: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = configuration.timeout
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(configuration.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.httpBody = body
        return request
    }

    /// Builds the JSON body for a structured-output request. Exposed for tests.
    public func messagesBody(system: String, user: String, schema: [String: Any]) throws -> Data {
        let body: [String: Any] = [
            "model": configuration.model,
            "max_tokens": configuration.maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": [
                "effort": configuration.effort,
                "format": ["type": "json_schema", "schema": schema],
            ],
            // Server-side fallback: if a safety classifier declines, Anthropic retries on its recommended model.
            "fallbacks": "default",
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// Sends one request and returns the JSON text Claude produced for `schema`.
    public func structuredJSON(system: String, user: String, schema: [String: Any]) async throws -> Data {
        guard !configuration.apiKey.isEmpty else { throw LLMError.missingKey }
        var request = request(path: "messages", method: "POST", body: try messagesBody(system: system, user: user, schema: schema))
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LLMError.network(error.localizedDescription)
        }
        return try Self.parseMessagesResponse(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Checks a key without generating anything (reads the model's metadata).
    public func validateKey() async throws {
        guard !configuration.apiKey.isEmpty else { throw LLMError.missingKey }
        let request = request(path: "models/\(configuration.model)", method: "GET", body: nil)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LLMError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw LLMError.invalidKey }
        guard (200..<300).contains(status) else { throw LLMError.http(status, Self.errorMessage(from: data)) }
    }

    static func errorMessage(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = object["error"] as? [String: Any], let message = error["message"] as? String {
            return message
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }

    /// Parses a Messages API response: checks the stop reason before reading content.
    public static func parseMessagesResponse(data: Data, status: Int) throws -> Data {
        if status == 401 || status == 403 { throw LLMError.invalidKey }
        guard (200..<300).contains(status) else { throw LLMError.http(status, errorMessage(from: data)) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.decoding("not JSON")
        }
        let stopReason = object["stop_reason"] as? String
        if stopReason == "refusal" { throw LLMError.refused }
        if stopReason == "max_tokens" { throw LLMError.truncated }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LLMError.emptyResponse }
        return Data(text.utf8)
    }
}

// MARK: - Meeting insights with Claude

public struct ClaudeInsightsGenerator: RemoteInsightsGenerating {
    public let client: AnthropicClient
    public var calendar: Calendar

    public init(client: AnthropicClient, calendar: Calendar = .current) {
        self.client = client
        self.calendar = calendar
    }

    static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["summary", "key_points", "topics", "decisions", "action_items"],
        "properties": [
            "summary": ["type": "string", "description": "3-5 sentence overview of the meeting."],
            "key_points": [
                "type": "array",
                "items": timedText,
            ],
            "topics": ["type": "array", "items": ["type": "string"]],
            "decisions": [
                "type": "array",
                "items": timedText,
            ],
            "action_items": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["task", "owner", "due_phrase", "due_date", "timestamp_seconds"],
                    "properties": [
                        "task": ["type": "string"],
                        "owner": ["anyOf": [["type": "string"], ["type": "null"]]],
                        "due_phrase": ["anyOf": [["type": "string"], ["type": "null"]]],
                        "due_date": ["anyOf": [["type": "string", "format": "date"], ["type": "null"]]],
                        "timestamp_seconds": ["type": "number"],
                    ],
                ],
            ],
        ],
    ]

    private static let timedText: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["text", "timestamp_seconds"],
        "properties": [
            "text": ["type": "string"],
            "timestamp_seconds": ["type": "number"],
        ],
    ]

    static let system = """
    You write meeting notes from a transcript. Use only what the transcript says; never add facts, names or dates \
    that are not in it. Write in plain, direct English. Timestamps are seconds from the start of the recording; for \
    each item use the timestamp of the line where it was said. Action items are concrete tasks someone committed to \
    or was asked to do: put the person's name as owner when it is clear (use the speaker labels as written), and give \
    the due date exactly as spoken in due_phrase plus an ISO date in due_date when it can be worked out from the \
    meeting date. Decisions are things the group settled. Leave lists empty rather than guessing.
    """

    static func prompt(for transcript: MeetingTranscript) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let weekday = DateFormatter()
        weekday.dateFormat = "EEEE"
        var lines = [
            "Meeting title: \(transcript.title)",
            "Meeting date: \(formatter.string(from: transcript.date)) (\(weekday.string(from: transcript.date)))",
            "Speakers: \(transcript.speakerNames.joined(separator: ", "))",
            "",
            "Transcript (seconds | speaker | text):",
        ]
        for line in transcript.lines {
            lines.append("\(Int(line.start.rounded())) | \(line.speakerName) | \(line.text)")
        }
        return lines.joined(separator: "\n")
    }

    struct Response: Decodable {
        struct Timed: Decodable {
            var text: String
            var timestamp_seconds: Double
        }
        struct Action: Decodable {
            var task: String
            var owner: String?
            var due_phrase: String?
            var due_date: String?
            var timestamp_seconds: Double
        }
        var summary: String
        var key_points: [Timed]
        var topics: [String]
        var decisions: [Timed]
        var action_items: [Action]
    }

    public func generateInsights(for transcript: MeetingTranscript) async throws -> MeetingInsights {
        let data = try await client.structuredJSON(system: Self.system, user: Self.prompt(for: transcript), schema: Self.schema)
        return try Self.insights(from: data, transcript: transcript, calendar: calendar)
    }

    static func insights(from data: Data, transcript: MeetingTranscript, calendar: Calendar) throws -> MeetingInsights {
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw LLMError.decoding(error.localizedDescription)
        }
        let keyByName = Dictionary(transcript.lines.map { ($0.speakerName.lowercased(), $0.speakerKey) }, uniquingKeysWith: { first, _ in first })
        let parser = DueDateParser(calendar: calendar)
        let isoFormatter = DateFormatter()
        isoFormatter.calendar = calendar
        isoFormatter.timeZone = calendar.timeZone
        isoFormatter.dateFormat = "yyyy-MM-dd"
        let clamp: (Double) -> TimeInterval = { max(0, min($0, max(transcript.duration, $0))) }

        let actions = response.action_items.compactMap { item -> ActionItemDraft? in
            let task = item.task.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { return nil }
            let owner = item.owner?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            var due = item.due_date.flatMap { isoFormatter.date(from: $0) }
            if due == nil, let phrase = item.due_phrase {
                due = parser.parse(phrase, reference: transcript.date)?.date
            }
            return ActionItemDraft(
                text: TextTools.capitalizeFirst(task),
                owner: owner,
                ownerSpeakerKey: owner.flatMap { keyByName[$0.lowercased()] },
                dueDate: due,
                duePhrase: item.due_phrase?.nilIfEmpty,
                timestamp: clamp(item.timestamp_seconds)
            )
        }
        return MeetingInsights(
            summary: response.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            keyPoints: response.key_points.filter { !$0.text.isEmpty }.map { KeyPoint(text: $0.text, timestamp: clamp($0.timestamp_seconds)) },
            topics: Array(response.topics.filter { !$0.isEmpty }.prefix(6)),
            decisions: response.decisions.filter { !$0.text.isEmpty }.map { DecisionDraft(text: $0.text, timestamp: clamp($0.timestamp_seconds)) },
            actionItems: actions,
            origin: .claude
        )
    }
}

// MARK: - Ask answers with Claude

public struct ClaudeAnswerGenerator: RemoteAnswerGenerating {
    public let client: AnthropicClient

    public init(client: AnthropicClient) {
        self.client = client
    }

    static let schema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["found", "claims"],
        "properties": [
            "found": ["type": "boolean"],
            "claims": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["text", "evidence_ids"],
                    "properties": [
                        "text": ["type": "string"],
                        "evidence_ids": ["type": "array", "items": ["type": "string"]],
                    ],
                ],
            ],
        ],
    ]

    static let system = """
    You answer questions about the user's own meetings using ONLY the numbered excerpts provided. Each claim must be \
    one short sentence supported by the excerpts it cites in evidence_ids (use the ids exactly as given, like "E2"). \
    Do not use outside knowledge and do not guess. If the excerpts do not answer the question, set found to false and \
    return no claims.
    """

    static func prompt(question: String, evidence: [Evidence]) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        var lines = ["Question: \(question)", "", "Excerpts:"]
        for item in evidence {
            lines.append("[\(item.id)] \"\(item.meetingTitle)\" (\(formatter.string(from: item.meetingDate))) at \(TimeFormat.clock(item.timestamp)), \(item.speakerName): \(item.context)")
        }
        return lines.joined(separator: "\n")
    }

    struct Response: Decodable {
        struct Claim: Decodable {
            var text: String
            var evidence_ids: [String]
        }
        var found: Bool
        var claims: [Claim]
    }

    public func answer(question: String, evidence: [Evidence]) async throws -> [RemoteClaim] {
        let data = try await client.structuredJSON(system: Self.system, user: Self.prompt(question: question, evidence: evidence), schema: Self.schema)
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw LLMError.decoding(error.localizedDescription)
        }
        guard response.found else { return [] }
        return response.claims.map { RemoteClaim(text: $0.text, evidenceIDs: $0.evidence_ids) }
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
