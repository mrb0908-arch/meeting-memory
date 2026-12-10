import EventKit
import MeetingMemoryKit

enum RemindersError: LocalizedError {
    case denied
    case noList

    var errorDescription: String? {
        switch self {
        case .denied: return "Meeting Memory isn't allowed to add reminders. Turn it on in System Settings › Privacy & Security › Reminders."
        case .noList: return "There's no Reminders list to add to. Open Reminders and create a list first."
        }
    }
}

/// Adds action items to Apple Reminders (default list), with due dates when they were spoken.
@MainActor
final class RemindersExporter {
    private let eventStore = EKEventStore()

    private func requestAccess() async throws {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        switch status {
        case .fullAccess, .authorized:
            return
        case .notDetermined:
            let granted = try await eventStore.requestFullAccessToReminders()
            if !granted { throw RemindersError.denied }
        default:
            throw RemindersError.denied
        }
    }

    /// Exports the items that aren't done and weren't exported before. Returns reminder ids by item id.
    func export(_ items: [ActionItem], meeting: Meeting) async throws -> [UUID: String] {
        try await requestAccess()
        guard let calendar = eventStore.defaultCalendarForNewReminders() ?? eventStore.calendars(for: .reminder).first else {
            throw RemindersError.noList
        }
        let pending = items.filter { item in
            guard !item.isDone else { return false }
            if let id = item.reminderID, eventStore.calendarItem(withIdentifier: id) != nil { return false }
            return true
        }
        var created: [UUID: String] = [:]
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .short
        for item in pending {
            let reminder = EKReminder(eventStore: eventStore)
            reminder.calendar = calendar
            reminder.title = item.owner.map { "\(item.text) (\($0))" } ?? item.text
            var notes = "From “\(meeting.title)” (\(dateFormatter.string(from: meeting.date))) at \(TimeFormat.clock(item.timestamp))."
            if let owner = item.owner { notes += "\nOwner: \(owner)" }
            if let phrase = item.duePhrase { notes += "\nSaid: “\(phrase)”" }
            reminder.notes = notes
            if let due = item.dueDate {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: due)
            }
            try eventStore.save(reminder, commit: false)
            created[item.id] = reminder.calendarItemIdentifier
        }
        if !created.isEmpty { try eventStore.commit() }
        return created
    }
}
