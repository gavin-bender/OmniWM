// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import EventKit
import Foundation

extension CalendarReader {
    struct WeekMove {
        let token: String
        let event: String
        let original: DateInterval
        let moved: DateInterval
    }

    func week(
        offset: Int, now: Date, calendar: Calendar, accessible: Bool
    ) -> (value: ShellCalendarWeek, links: [String: URL])? {
        guard let anchor = calendar.date(byAdding: .weekOfYear, value: offset, to: now),
              let interval = calendar.dateInterval(of: .weekOfYear, for: anchor),
              let last = calendar.date(byAdding: .day, value: -1, to: interval.end)
        else { return nil }

        let range = DateIntervalFormatter()
        range.calendar = calendar
        range.timeZone = calendar.timeZone
        range.dateTemplate = "MMMd"
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMd")
        let hourFormatter = DateFormatter()
        hourFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        hourFormatter.setLocalizedDateFormatFromTemplate("j")
        let hours = (0 ..< 24).map { hourFormatter.string(from: Date(timeIntervalSince1970: Double($0 * 3600))) }
        let (values, links) = accessible ? eventValues(in: interval, calendar: calendar) : ([], [:])
        let days = (0 ..< 7).compactMap { offset -> ShellCalendarWeek.Day? in
            guard let start = calendar.date(byAdding: .day, value: offset, to: interval.start),
                  let end = calendar.date(byAdding: .day, value: 1, to: start)
            else { return nil }
            let events = values.compactMap { entry($0, start: start, end: end, calendar: calendar) }
            return ShellCalendarWeek.Day(
                date: ShellCalendarWeek.isoDay(start, in: calendar),
                number: calendar.component(.day, from: start),
                weekday: calendar.shortStandaloneWeekdaySymbols[calendar.component(.weekday, from: start) - 1],
                label: formatter.string(from: start), start: start.timeIntervalSince1970,
                today: calendar.isDate(start, inSameDayAs: now), events: events
            )
        }
        var week = ShellCalendarWeek(
            title: range.string(from: interval.start, to: last),
            zone: calendar.timeZone.abbreviation(for: anchor) ?? calendar.timeZone.identifier,
            hours: hours, days: days
        )
        if accessible, EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            week.destinations = store.calendars(for: .event).filter(\.allowsContentModifications).map {
                ShellCalendarWeek.Destination(id: $0.calendarIdentifier, title: $0.title, color: Self.hex($0.cgColor))
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            week.defaultDestination = store.defaultCalendarForNewEvents?.calendarIdentifier
        }
        return (week, links)
    }

    private func entry(
        _ event: ShellCalendarEvent, start: Date, end: Date, calendar: Calendar
    ) -> ShellCalendarWeek.Entry? {
        let from = Date(timeIntervalSince1970: event.start)
        let to = Date(timeIntervalSince1970: event.end)
        guard from < end, max(to, from.addingTimeInterval(1)) > start else { return nil }
        let last = event.allDay && to > from ? to.addingTimeInterval(-1) : to
        let startMinute = from <= start ? 0 : ShellCalendarWeek.minute(from, in: calendar)
        let endMinute = to >= end ? 1440 : max(startMinute + 1, ShellCalendarWeek.minute(to, in: calendar))
        return ShellCalendarWeek.Entry(
            event: event, startMinute: startMinute, endMinute: endMinute,
            startDay: ShellCalendarWeek.isoDay(from, in: calendar),
            endDay: ShellCalendarWeek.isoDay(last, in: calendar),
            startTime: ShellCalendarWeek.clock(ShellCalendarWeek.minute(from, in: calendar)),
            endTime: ShellCalendarWeek.clock(ShellCalendarWeek.minute(to, in: calendar))
        )
    }

    static func identifier(of event: EKEvent) -> String {
        "\(event.calendarItemIdentifier)@\(Int(event.startDate.timeIntervalSince1970))"
    }

    static func canEdit(_ event: EKEvent) -> Bool {
        event.calendar.allowsContentModifications && (event.organizer?.isCurrentUser ?? true)
    }

    private func event(for id: String) -> EKEvent? {
        guard let separator = id.lastIndex(of: "@"),
              let stamp = Int64(id[id.index(after: separator)...]),
              (-62_135_596_800 ... 253_402_300_799).contains(stamp)
        else { return nil }
        let start = Date(timeIntervalSince1970: Double(stamp))
        return events(from: start, to: start.addingTimeInterval(1)).first { Self.identifier(of: $0) == id }
    }

    func performEdit(_ edit: ShellCalendarEdit, calendar: Calendar = .autoupdatingCurrent) -> ShellCalendarEditResult {
        var result = ShellCalendarEditResult(request: edit.request)
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            result.error = "access"
            return result
        }
        do {
            switch edit.kind {
            case .save: try saveWeekEvent(edit, calendar: calendar)
            case .remove:
                let event = try editableEvent(edit.event)
                try store.remove(event, span: .thisEvent, commit: true)
            case .move: result.undo = try moveWeekEvent(edit, calendar: calendar)
            case .undo: try undoWeekMove(edit)
            }
        } catch let error as WeekEditError {
            result.error = error.rawValue
        } catch {
            result.error = "saveFailed"
        }
        return result
    }

    private enum WeekEditError: String, Error {
        case unavailable, readOnly, invalidTime, missingTitle, destination, moved
    }

    private func editableEvent(_ id: String?) throws -> EKEvent {
        guard let id, let event = event(for: id) else { throw WeekEditError.unavailable }
        guard Self.canEdit(event) else { throw WeekEditError.readOnly }
        return event
    }

    private func saveWeekEvent(_ edit: ShellCalendarEdit, calendar: Calendar) throws {
        guard let title = edit.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw WeekEditError.missingTitle
        }
        guard let interval = edit.interval(in: calendar) else { throw WeekEditError.invalidTime }
        let event = if let id = edit.event { try editableEvent(id) } else { EKEvent(eventStore: store) }
        guard let destination = edit.destination.flatMap(store.calendar(withIdentifier:)),
              destination.allowsContentModifications, destination.allowedEntityTypes.contains(.event)
        else { throw WeekEditError.destination }
        let sameStart = event.startDate.map { unchangedWallTime($0, day: edit.startDay, time: edit.startTime, calendar: calendar) } ?? false
        let sameEnd = event.endDate.map { unchangedWallTime($0, day: edit.endDay, time: edit.endTime, calendar: calendar) } ?? false
        let keepTimedDates = edit.allDay != true && !event.isAllDay
        let start = keepTimedDates && sameStart ? event.startDate ?? interval.start : interval.start
        let end = keepTimedDates && sameEnd ? event.endDate ?? interval.end : interval.end
        guard end > start else { throw WeekEditError.invalidTime }
        event.title = title
        event.location = edit.location.flatMap { $0.isEmpty ? nil : $0 }
        event.calendar = destination
        event.isAllDay = edit.allDay == true
        event.startDate = start
        event.endDate = end
        try save(event)
    }

    private func unchangedWallTime(_ date: Date, day: String?, time: String?, calendar: Calendar) -> Bool {
        ShellCalendarWeek.isoDay(date, in: calendar) == day &&
            ShellCalendarWeek.clock(ShellCalendarWeek.minute(date, in: calendar)) == time
    }

    private func moveWeekEvent(_ edit: ShellCalendarEdit, calendar: Calendar) throws -> String {
        let event = try editableEvent(edit.event)
        guard !event.isAllDay, let day = edit.startDay.flatMap(ShellCalendarDay.init)?.date(in: calendar),
              let start = ShellCalendarEdit.date(day, time: edit.startTime, calendar: calendar),
              let oldStart = event.startDate, let oldEnd = event.endDate, oldEnd >= oldStart
        else { throw WeekEditError.invalidTime }
        let original = DateInterval(start: oldStart, end: oldEnd)
        let moved = DateInterval(start: start, duration: original.duration)
        event.startDate = moved.start
        event.endDate = moved.end
        try save(event)
        let token = UUID().uuidString
        lastWeekMove = WeekMove(token: token, event: Self.identifier(of: event), original: original, moved: moved)
        return token
    }

    private func undoWeekMove(_ edit: ShellCalendarEdit) throws {
        guard let lastWeekMove, lastWeekMove.token == edit.event else { throw WeekEditError.moved }
        let event = try editableEvent(lastWeekMove.event)
        guard event.startDate == lastWeekMove.moved.start, event.endDate == lastWeekMove.moved.end else {
            throw WeekEditError.moved
        }
        event.startDate = lastWeekMove.original.start
        event.endDate = lastWeekMove.original.end
        try save(event)
        self.lastWeekMove = nil
    }

    private func save(_ event: EKEvent) throws {
        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            event.rollback()
            throw error
        }
    }
}
