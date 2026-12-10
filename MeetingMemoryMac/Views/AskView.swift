import MeetingMemoryKit
import SwiftUI

/// Ask questions; answers come only from your meetings, and every claim cites a meeting and a moment.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    private let suggestions = [
        "What did we decide?",
        "Who is doing what next?",
        "When is the deadline?",
        "What did we say about pricing?",
    ]

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .foregroundStyle(Theme.accent)
                    TextField("Ask anything about your meetings…", text: $model.askDraft)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($fieldFocused)
                        .onSubmit(submit)
                        .accessibilityIdentifier("askField")
                    if model.isAsking {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(action: submit) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.askDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        .keyboardShortcut(.defaultAction)
                        .help("Ask")
                        .accessibilityIdentifier("askButton")
                    }
                }
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(fieldFocused ? Theme.accent.opacity(0.7) : Color.secondary.opacity(0.25)))

                HStack(spacing: 6) {
                    Image(systemName: "quote.bubble")
                    Text(sourceLine)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(16)

            Divider()

            if model.answers.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(model.answers) { answer in
                            AnswerCard(answer: answer)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle("Ask")
        .toolbar {
            ToolbarItem {
                Button {
                    model.clearAnswers()
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(model.answers.isEmpty)
                .help("Clear answers")
            }
        }
        .onAppear { fieldFocused = true }
    }

    private var sourceLine: String {
        if model.settings.useClaudeForAsk && KeychainStore.hasAPIKey {
            return "Answers only from your meetings. Claude writes them from matching transcript lines."
        }
        return "Answers only from your meetings, found on this Mac."
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(model.meetings.isEmpty ? "Add a meeting first, then ask about it." : "Ask about decisions, owners, dates or anything that was said.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !model.meetings.isEmpty {
                VStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            model.askDraft = suggestion
                            submit()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() {
        let question = model.askDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !model.isAsking else { return }
        Task {
            await model.ask(question)
            model.askDraft = ""
        }
    }
}

struct AnswerCard: View {
    @Environment(AppModel.self) private var model
    let answer: AskAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(answer.question)
                    .font(.headline)
                Spacer()
                Badge(
                    text: answer.origin.label,
                    systemImage: answer.origin == .claude ? "sparkles" : "lock.fill",
                    tint: answer.origin == .claude ? .purple : .green
                )
            }
            if answer.notFound {
                Label(AskAnswer.notFoundMessage, systemImage: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("answerNotFound")
            } else {
                ForEach(answer.claims) { claim in
                    VStack(alignment: .leading, spacing: 6) {
                        Group {
                            if let speaker = claim.speakerName {
                                Text("\(speaker): ").fontWeight(.semibold) + Text("“\(claim.text)”")
                            } else {
                                Text(claim.text)
                            }
                        }
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("answerClaim")
                        FlowLayout(spacing: 6) {
                            ForEach(claim.citations) { citation in
                                CitationChip(citation: citation)
                            }
                        }
                    }
                }
            }
            if let note = answer.note {
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

struct CitationChip: View {
    @Environment(AppModel.self) private var model
    let citation: Citation

    var body: some View {
        Button {
            model.play(citation)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.circle.fill")
                Text(citation.meetingTitle)
                    .lineLimit(1)
                Text("·")
                Text(TimeFormat.clock(citation.timestamp))
                    .monospacedDigit()
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(Theme.accent)
            .background(Theme.accent.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Play “\(citation.meetingTitle)” from \(TimeFormat.clock(citation.timestamp)) (\(citation.meetingDate.formatted(date: .abbreviated, time: .omitted)))")
        .accessibilityLabel("Play \(citation.meetingTitle) at \(TimeFormat.clock(citation.timestamp))")
        .accessibilityIdentifier("citationButton")
    }
}
