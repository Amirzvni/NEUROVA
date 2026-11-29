@preconcurrency import EventKit
import Foundation
import NeurovaStore

enum CalendarAccessError: Error { case denied, noCalendar }

/// Adds one item to the system Calendar or Reminders. Used only by `CalendarExporter` after the student approved
/// that exact item. Calendar events use write-only access: NEUROVA can add, but never read, your calendar.
final class EventKitWriter: ExternalCalendarWriter, @unchecked Sendable {
    private let store = EKEventStore()

    func addEvent(title: String, start: Date, end: Date, notes: String) async throws -> String {
        guard try await store.requestWriteOnlyAccessToEvents() else { throw CalendarAccessError.denied }
        guard let calendar = store.defaultCalendarForNewEvents else { throw CalendarAccessError.noCalendar }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.startDate = start
        event.endDate = max(end, start.addingTimeInterval(15 * 60))
        event.notes = notes.isEmpty ? nil : notes
        try store.save(event, span: .thisEvent, commit: true)
        return event.eventIdentifier ?? UUID().uuidString
    }

    func addReminder(title: String, due: Date, notes: String) async throws -> String {
        guard try await store.requestFullAccessToReminders() else { throw CalendarAccessError.denied }
        guard let list = store.defaultCalendarForNewReminders() else { throw CalendarAccessError.noCalendar }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.title = title
        reminder.notes = notes.isEmpty ? nil : notes
        reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        try store.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }
}
