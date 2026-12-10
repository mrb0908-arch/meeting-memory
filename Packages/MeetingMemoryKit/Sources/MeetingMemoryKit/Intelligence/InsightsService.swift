import Foundation

/// Produces insights entirely on this device.
public struct LocalInsightsGenerator: Sendable {
    public var actionItems: ActionItemExtractor
    public var decisions: DecisionExtractor
    public var summarizer: ExtractiveSummarizer

    public init(calendar: Calendar = .current) {
        actionItems = ActionItemExtractor(calendar: calendar)
        decisions = DecisionExtractor()
        summarizer = ExtractiveSummarizer()
    }

    public func generate(for transcript: MeetingTranscript) -> MeetingInsights {
        let decisionDrafts = decisions.extract(from: transcript)
        let actionDrafts = actionItems.extract(from: transcript)
        let summary = summarizer.summarize(transcript, decisions: decisionDrafts, actionItems: actionDrafts)
        return MeetingInsights(
            summary: summary.summary,
            keyPoints: summary.keyPoints,
            topics: summary.topics,
            decisions: decisionDrafts,
            actionItems: actionDrafts,
            origin: .onDevice
        )
    }
}

/// A cloud model that can write richer insights (used only when the user adds an API key).
public protocol RemoteInsightsGenerating: Sendable {
    func generateInsights(for transcript: MeetingTranscript) async throws -> MeetingInsights
}

public struct InsightsResult: Sendable {
    public var insights: MeetingInsights
    /// Set when the remote model was requested but the on-device fallback was used.
    public var note: String?
}

/// Chooses between the remote model and the on-device generator, falling back on any failure
/// so a meeting always ends up with a summary, decisions and action items.
public struct InsightsService: Sendable {
    public var local: LocalInsightsGenerator
    public var remote: (any RemoteInsightsGenerating)?

    public init(local: LocalInsightsGenerator = LocalInsightsGenerator(), remote: (any RemoteInsightsGenerating)? = nil) {
        self.local = local
        self.remote = remote
    }

    public func generate(for transcript: MeetingTranscript) async -> InsightsResult {
        if transcript.isEmpty {
            return InsightsResult(insights: local.generate(for: transcript), note: nil)
        }
        guard let remote else {
            return InsightsResult(insights: local.generate(for: transcript), note: nil)
        }
        do {
            let insights = try await remote.generateInsights(for: transcript)
            if insights.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LLMError.emptyResponse
            }
            return InsightsResult(insights: insights, note: nil)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return InsightsResult(
                insights: local.generate(for: transcript),
                note: "Claude couldn't write this summary (\(reason)), so Meeting Memory used its on-device summary."
            )
        }
    }
}
