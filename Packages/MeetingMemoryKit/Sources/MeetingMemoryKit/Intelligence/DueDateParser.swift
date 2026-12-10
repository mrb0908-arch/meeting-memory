import Foundation

public struct DueDateMatch: Hashable, Sendable {
    public var date: Date
    /// The words that set the date, as spoken ("by Friday").
    public var phrase: String
    /// Where the phrase sits in the original sentence.
    public var range: Range<String.Index>
}

/// Resolves spoken due dates ("by Friday", "end of the month", "March third") against the
/// meeting date, so a meeting imported weeks later still gets the right deadline.
public struct DueDateParser: Sendable {
    public var calendar: Calendar

    public init(calendar: Calendar = .current) {
        var calendar = calendar
        calendar.firstWeekday = 2 // weeks start on Monday for "this week" / "next week"
        self.calendar = calendar
    }

    private static let lead = #"(?:(?:by|before|on|until|till|due|no later than|for)\s+)?"#
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months: [String: Int] = [
        "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5,
        "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sept": 9, "sep": 9,
        "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    ]
    private static let ordinalWords: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
        "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14, "fifteenth": 15, "sixteenth": 16,
        "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20, "twenty first": 21, "twenty-first": 21,
        "twenty second": 22, "twenty-second": 22, "twenty third": 23, "twenty-third": 23, "twenty fourth": 24,
        "twenty-fourth": 24, "twenty fifth": 25, "twenty-fifth": 25, "twenty sixth": 26, "twenty-sixth": 26,
        "twenty seventh": 27, "twenty-seventh": 27, "twenty eighth": 28, "twenty-eighth": 28, "twenty ninth": 29,
        "twenty-ninth": 29, "thirtieth": 30, "thirty first": 31, "thirty-first": 31,
    ]
    private static let numberWords: [String: Int] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "couple of": 2, "a couple of": 2, "few": 3, "a few": 3,
    ]

    private static let monthAlternation = months.keys.sorted { $0.count > $1.count }.joined(separator: "|")
    private static let ordinalAlternation = ordinalWords.keys.sorted { $0.count > $1.count }
        .map { $0.replacingOccurrences(of: " ", with: #"\s"#) }.joined(separator: "|")

    private enum Kind {
        case today, tomorrow, dayAfterTomorrow, endOfWeek, nextWeek, endOfMonth, nextMonth
        case relative, weekday, monthDay, dayOfMonth, numeric
    }

    private static let rules: [(Kind, Rx)] = [
        (.dayAfterTomorrow, Rx(lead + #"\bthe day after tomorrow\b"#)),
        (.tomorrow, Rx(lead + #"\btomorrow(?:\s+(?:morning|afternoon|evening|night))?\b"#)),
        (.today, Rx(lead + #"\b(?:end of (?:the )?day|eod|close of business|cob|today|tonight|this (?:afternoon|evening))\b"#)),
        (.endOfWeek, Rx(lead + #"\b(?:(?:the )?end of (?:the |this )?week|eow|this week)\b"#)),
        (.nextWeek, Rx(lead + #"\bnext week\b"#)),
        (.endOfMonth, Rx(lead + #"\b(?:(?:the )?end of (?:the |this )?month|eom|this month)\b"#)),
        (.nextMonth, Rx(lead + #"\bnext month\b"#)),
        (.relative, Rx(lead + #"\b(?:in|within)\s+(?<count>\d+|a couple of|a few|couple of|few|an?|one|two|three|four|five|six|seven|eight|nine|ten)\s+(?<unit>days?|weeks?|months?)\b"#)),
        (.monthDay, Rx(lead + #"\b(?<month>"# + monthAlternation + #")\.?\s+(?:the\s+)?(?<day>\d{1,2}(?:st|nd|rd|th)?|"# + ordinalAlternation + #")(?:,?\s+(?<year>\d{4}))?\b"#)),
        (.dayOfMonth, Rx(lead + #"\b(?:the\s+)?(?<day>\d{1,2}(?:st|nd|rd|th)?|"# + ordinalAlternation + #")\s+of\s+(?<month>"# + monthAlternation + #")\b"#)),
        (.numeric, Rx(lead + #"\b(?<month>1[0-2]|0?[1-9])/(?<day>3[01]|[12]\d|0?[1-9])(?:/(?<year>\d{2,4}))?\b"#)),
        (.weekday, Rx(lead + #"\b(?<modifier>this coming|this|next|coming)?\s*(?<weekday>monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#)),
    ]

    /// The first due date mentioned in `text`, resolved against `reference` (the meeting date).
    public func parse(_ text: String, reference: Date) -> DueDateMatch? {
        var best: DueDateMatch?
        for (kind, rx) in Self.rules {
            for match in rx.matches(in: text) {
                guard let date = resolve(kind, match: match, reference: reference) else { continue }
                let phrase = match.value.trimmingCharacters(in: .whitespaces)
                let candidate = DueDateMatch(date: date, phrase: phrase, range: match.range)
                if let current = best {
                    // Prefer the earliest mention; on ties prefer the longer phrase.
                    if candidate.range.lowerBound < current.range.lowerBound ||
                        (candidate.range.lowerBound == current.range.lowerBound && candidate.phrase.count > current.phrase.count) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
                break
            }
        }
        return best
    }

    private func startOfDay(_ date: Date) -> Date { calendar.startOfDay(for: date) }

    private func add(_ component: Calendar.Component, _ value: Int, to date: Date) -> Date {
        calendar.date(byAdding: component, value: value, to: date) ?? date
    }

    private func resolve(_ kind: Kind, match: RxMatch, reference: Date) -> Date? {
        let today = startOfDay(reference)
        switch kind {
        case .today:
            return today
        case .tomorrow:
            return add(.day, 1, to: today)
        case .dayAfterTomorrow:
            return add(.day, 2, to: today)
        case .endOfWeek:
            // Friday of this week; on weekends, the coming Friday.
            let weekday = calendar.component(.weekday, from: today) // 1 = Sunday
            let daysToFriday = (6 - weekday + 7) % 7
            return add(.day, daysToFriday, to: today)
        case .nextWeek:
            guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today) else { return nil }
            return add(.day, 7, to: thisWeek.start)
        case .endOfMonth:
            guard let month = calendar.dateInterval(of: .month, for: today) else { return nil }
            return add(.day, -1, to: month.end)
        case .nextMonth:
            guard let month = calendar.dateInterval(of: .month, for: today) else { return nil }
            return month.end
        case .relative:
            let countText = (match.group("count") ?? "1").lowercased()
            let count = Int(countText) ?? Self.numberWords[countText] ?? 1
            let unit = (match.group("unit") ?? "day").lowercased()
            if unit.hasPrefix("week") { return add(.day, 7 * count, to: today) }
            if unit.hasPrefix("month") { return add(.month, count, to: today) }
            return add(.day, count, to: today)
        case .weekday:
            guard let name = match.group("weekday")?.lowercased(), let index = Self.weekdays.firstIndex(of: name) else { return nil }
            let target = index + 1 // Calendar weekday, 1 = Sunday
            let current = calendar.component(.weekday, from: today)
            var delta = (target - current + 7) % 7
            if delta == 0 { delta = 7 }
            var date = add(.day, delta, to: today)
            if match.group("modifier")?.lowercased() == "next",
               calendar.isDate(date, equalTo: today, toGranularity: .weekOfYear) {
                date = add(.day, 7, to: date)
            }
            return date
        case .monthDay, .dayOfMonth, .numeric:
            let monthText = (match.group("month") ?? "").lowercased()
            guard let month = Int(monthText) ?? Self.months[monthText],
                  let day = dayNumber(match.group("day")) else { return nil }
            var year = calendar.component(.year, from: today)
            if let yearText = match.group("year"), var explicit = Int(yearText) {
                if explicit < 100 { explicit += 2000 }
                year = explicit
                return calendar.date(from: DateComponents(year: year, month: month, day: day))
            }
            guard var date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
            // A date well in the past means next year ("January 5" said in December).
            if date < add(.day, -14, to: today) {
                date = calendar.date(from: DateComponents(year: year + 1, month: month, day: day)) ?? date
            }
            return date
        }
    }

    private func dayNumber(_ text: String?) -> Int? {
        guard let text = text?.lowercased() else { return nil }
        let normalized = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if let word = Self.ordinalWords[normalized] { return word }
        let digits = normalized.prefix { $0.isNumber }
        guard let value = Int(digits), (1...31).contains(value) else { return nil }
        return value
    }
}
