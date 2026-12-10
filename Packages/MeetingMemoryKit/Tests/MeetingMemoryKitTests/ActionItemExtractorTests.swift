import XCTest
@testable import MeetingMemoryKit

final class ActionItemExtractorTests: XCTestCase {
    private let extractor = ActionItemExtractor(calendar: Fixtures.calendar)

    private func items(_ lines: [TranscriptLine], date: Date = Fixtures.wednesday) -> [ActionItemDraft] {
        extractor.extract(from: MeetingTranscript(title: "Test", date: date, duration: 120, lines: lines))
    }

    private func item(containing text: String, in items: [ActionItemDraft], file: StaticString = #filePath, line: UInt = #line) -> ActionItemDraft? {
        let found = items.first { $0.text.localizedCaseInsensitiveContains(text) }
        if found == nil {
            XCTFail("No action item containing “\(text)”. Got: \(items.map(\.text))", file: file, line: line)
        }
        return found
    }

    func testSampleMeetingActionItemsHaveOwnersAndDueDates() throws {
        let result = extractor.extract(from: Fixtures.sampleTranscript())

        let pressKit = try XCTUnwrap(item(containing: "press kit", in: result))
        XCTAssertEqual(pressKit.text, "Update the press kit and the landing page")
        XCTAssertEqual(pressKit.owner, "Jordan")
        XCTAssertEqual(pressKit.ownerSpeakerKey, "S2")
        XCTAssertEqual(Fixtures.day(pressKit.dueDate), "2026-12-11") // "by Friday", said on Wednesday the 9th
        XCTAssertEqual(pressKit.duePhrase, "by Friday")

        let checklist = try XCTUnwrap(item(containing: "onboarding checklist", in: result))
        XCTAssertEqual(checklist.text, "Write the onboarding checklist")
        XCTAssertEqual(checklist.owner, "Priya")
        XCTAssertEqual(checklist.ownerSpeakerKey, "S3")
        XCTAssertEqual(Fixtures.day(checklist.dueDate), "2026-12-15") // "by next Tuesday"

        let video = try XCTUnwrap(item(containing: "demo video", in: result))
        XCTAssertEqual(video.owner, "Priya")
        XCTAssertNil(video.dueDate)

        let budget = try XCTUnwrap(item(containing: "ad budget", in: result))
        XCTAssertNil(budget.owner, "“We need to…” has no single owner")
        XCTAssertEqual(Fixtures.day(budget.dueDate), "2026-12-31") // "before the end of the month"

        let marketing = try XCTUnwrap(item(containing: "marketing team", in: result))
        XCTAssertEqual(marketing.owner, "Alex")

        let faq = try XCTUnwrap(item(containing: "FAQ", in: result))
        XCTAssertEqual(faq.owner, "Jordan")
        XCTAssertEqual(Fixtures.day(faq.dueDate), "2026-12-10") // "tomorrow"

        let support = try XCTUnwrap(item(containing: "support", in: result))
        XCTAssertEqual(support.owner, "Jordan")

        XCTAssertEqual(result.count, 7, "Unexpected items: \(result.map(\.text))")
        XCTAssertFalse(result.contains { $0.text.lowercased().hasPrefix("do that") }, "“I can do that” is not a task on its own")
        XCTAssertFalse(result.contains { $0.text.lowercased().contains("careful") }, "“we need to be careful” is not a task")
    }

    func testTimestampsPointAtTheSentenceThatCreatedTheItem() throws {
        let result = extractor.extract(from: Fixtures.sampleTranscript())
        let faq = try XCTUnwrap(item(containing: "FAQ", in: result))
        // Jordan's line starts at 101.9 s; the FAQ sentence is the second sentence of that line.
        XCTAssertGreaterThan(faq.timestamp, 101.9)
        XCTAssertLessThan(faq.timestamp, 107)
    }

    func testRequestAnsweredByAnotherSpeakerIsOwnedByThatSpeaker() throws {
        let result = items([
            Fixtures.line("Sam", "S1", 0, "Could you send the contract to legal?"),
            Fixtures.line("Dana", "S2", 6, "Sure, no problem."),
        ])
        let contract = try XCTUnwrap(result.first)
        XCTAssertEqual(contract.text, "Send the contract to legal")
        XCTAssertEqual(contract.owner, "Dana")
        XCTAssertEqual(contract.ownerSpeakerKey, "S2")
    }

    func testNamedThirdPartyCommitmentAndExplicitMarker() {
        let result = items([
            Fixtures.line("Sam", "S1", 0, "Dana will book the venue for the offsite."),
            Fixtures.line("Sam", "S1", 6, "Action item: circulate the slides to the whole team."),
            Fixtures.line("Dana", "S2", 12, "Next steps: Sam'll email the vendor by March 3rd."),
        ])
        let venue = result.first { $0.text.contains("venue") }
        XCTAssertEqual(venue?.owner, "Dana")
        let slides = result.first { $0.text.contains("slides") }
        XCTAssertEqual(slides?.text, "Circulate the slides to the whole team")
        XCTAssertNil(slides?.owner)
        let vendor = result.first { $0.text.contains("vendor") }
        XCTAssertEqual(vendor?.owner, "Sam")
        XCTAssertEqual(Fixtures.day(vendor?.dueDate), "2027-03-03", "A month already past this year means next year")
    }

    func testSmallTalkAndQuestionsAreNotActionItems() {
        let result = items([
            Fixtures.line("Sam", "S1", 0, "I think that's a great idea."),
            Fixtures.line("Dana", "S2", 5, "I'll be honest, I wasn't sure at first."),
            Fixtures.line("Sam", "S1", 10, "Should we also look at the pricing page?"),
            Fixtures.line("Dana", "S2", 15, "Let me share my screen."),
            Fixtures.line("Sam", "S1", 20, "I'll do it."),
            Fixtures.line("Dana", "S2", 25, "Okay, sounds good."),
        ])
        XCTAssertTrue(result.isEmpty, "Expected no action items, got \(result.map(\.text))")
    }

    func testDuplicatesCollapseKeepingTheMoreSpecificItem() {
        let result = items([
            Fixtures.line("Sam", "S1", 0, "We need to update the pricing page."),
            Fixtures.line("Dana", "S2", 5, "I'll update the pricing page by Thursday."),
        ])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.owner, "Dana")
        XCTAssertEqual(Fixtures.day(result.first?.dueDate), "2026-12-10")
    }

    func testEmptyTranscriptHasNoItems() {
        XCTAssertTrue(items([]).isEmpty)
    }
}

final class DueDateParserTests: XCTestCase {
    private let parser = DueDateParser(calendar: Fixtures.calendar)

    private func day(_ text: String, from reference: Date = Fixtures.wednesday) -> String? {
        Fixtures.day(parser.parse(text, reference: reference)?.date)
    }

    func testRelativeDays() {
        XCTAssertEqual(day("send it today"), "2026-12-09")
        XCTAssertEqual(day("by end of day"), "2026-12-09")
        XCTAssertEqual(day("draft the FAQ tomorrow"), "2026-12-10")
        XCTAssertEqual(day("the day after tomorrow"), "2026-12-11")
        XCTAssertEqual(day("within two weeks"), "2026-12-23")
        XCTAssertEqual(day("in 3 days"), "2026-12-12")
        XCTAssertEqual(day("in a month"), "2027-01-09")
    }

    func testWeekdays() {
        XCTAssertEqual(day("by Friday"), "2026-12-11")
        XCTAssertEqual(day("on Monday"), "2026-12-14")
        XCTAssertEqual(day("next Tuesday"), "2026-12-15")
        XCTAssertEqual(day("by Wednesday"), "2026-12-16", "The same weekday means a week from now")
        // Said on a Monday, "next Friday" is the Friday of the following week.
        XCTAssertEqual(day("next Friday", from: Fixtures.monday), "2026-12-18")
        XCTAssertEqual(day("this Friday", from: Fixtures.monday), "2026-12-11")
    }

    func testWeeksAndMonths() {
        XCTAssertEqual(day("by the end of the week"), "2026-12-11")
        XCTAssertEqual(day("sometime next week"), "2026-12-14")
        XCTAssertEqual(day("before the end of the month"), "2026-12-31")
        XCTAssertEqual(day("next month"), "2027-01-01")
    }

    func testCalendarDates() {
        XCTAssertEqual(day("by December 18th"), "2026-12-18")
        XCTAssertEqual(day("on the 22nd of December"), "2026-12-22")
        XCTAssertEqual(day("move the launch to March third"), "2027-03-03")
        XCTAssertEqual(day("due 1/15"), "2027-01-15")
        XCTAssertEqual(day("on March 3, 2027"), "2027-03-03")
    }

    func testPhraseAndRangeCoverTheSpokenWords() throws {
        let text = "Update the press kit by Friday please"
        let match = try XCTUnwrap(parser.parse(text, reference: Fixtures.wednesday))
        XCTAssertEqual(match.phrase, "by Friday")
        XCTAssertEqual(String(text[match.range]).trimmingCharacters(in: .whitespaces), "by Friday")
    }

    func testTextWithoutDatesReturnsNil() {
        XCTAssertNil(parser.parse("Let's think about the roadmap", reference: Fixtures.wednesday))
        XCTAssertNil(parser.parse("We may revisit it", reference: Fixtures.wednesday), "“may” alone is not a month")
    }
}
