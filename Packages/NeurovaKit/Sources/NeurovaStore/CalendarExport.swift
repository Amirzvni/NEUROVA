import Foundation
import GRDB
import NeurovaDomain

/// What NEUROVA would add to the system Calendar or Reminders. A draft writes nothing; it is shown to the student first.
public struct ExportDraft: Sendable, Equatable {
    public enum Target: String, Sendable { case calendarEvent, reminder }
    public enum Source: Sendable, Equatable { case calendarItem(String), planItem(String) }
    public var target: Target
    public var source: Source
    public var title: String
    public var start: Date
    public var end: Date?
    public var notes: String
    public init(target: Target, source: Source, title: String, start: Date, end: Date?, notes: String) {
        self.target = target; self.source = source; self.title = title; self.start = start; self.end = end; self.notes = notes
    }
}

/// The student's "Add" for exactly one draft, at one moment. Only the confirmation sheet creates these
/// (by convention and review: nothing in the app or NeurovaKit creates one on its own).
public struct ExportApproval: Sendable, Equatable {
    public let draft: ExportDraft
    public let approvedAt: Date
    public init(confirming draft: ExportDraft, at date: Date = .now) { self.draft = draft; self.approvedAt = date }
}

/// The system calendar, behind a protocol (EventKit in the app, a fake in tests).
public protocol ExternalCalendarWriter: Sendable {
    func addEvent(title: String, start: Date, end: Date, notes: String) async throws -> String
    func addReminder(title: String, due: Date, notes: String) async throws -> String
}

public enum CalendarExportError: Error, Equatable { case sourceMissing }

/// The only path from NEUROVA data to the system Calendar/Reminders: one approved draft → at most one external item.
/// Exporting the same source again returns the existing item instead of creating a duplicate.
public struct CalendarExporter: Sendable {
    let db: AppDatabase
    let writer: any ExternalCalendarWriter
    public init(_ db: AppDatabase, writer: any ExternalCalendarWriter) { self.db = db; self.writer = writer }

    public func export(_ approval: ExportApproval) async throws -> String {
        let d = approval.draft
        if let existing = try existingRef(d.source) { return existing }
        let ref: String
        switch d.target {
        case .calendarEvent: ref = try await writer.addEvent(title: d.title, start: d.start, end: d.end ?? d.start.addingTimeInterval(3600), notes: d.notes)
        case .reminder: ref = try await writer.addReminder(title: d.title, due: d.start, notes: d.notes)
        }
        try record(ref, for: d.source)
        return ref
    }

    func record(_ ref: String, for source: ExportDraft.Source) throws {
        try db.writer.write { db in
            switch source {
            case .calendarItem(let id): try db.execute(sql: "UPDATE calendar_item SET external_ref = ? WHERE id = ?", arguments: [ref, id])
            case .planItem(let id): try db.execute(sql: "UPDATE study_plan_item SET external_ref = ? WHERE id = ?", arguments: [ref, id])
            }
        }
    }

    func existingRef(_ source: ExportDraft.Source) throws -> String? {
        try db.writer.read { db in
            switch source {
            case .calendarItem(let id):
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM calendar_item WHERE id = ?", arguments: [id]) == true else { throw CalendarExportError.sourceMissing }
                return try String.fetchOne(db, sql: "SELECT external_ref FROM calendar_item WHERE id = ?", arguments: [id])
            case .planItem(let id):
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM study_plan_item WHERE id = ?", arguments: [id]) == true else { throw CalendarExportError.sourceMissing }
                return try String.fetchOne(db, sql: "SELECT external_ref FROM study_plan_item WHERE id = ?", arguments: [id])
            }
        }
    }
}
