// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import EventKit
import Foundation

enum PomodoroReminderCommand: Equatable, Sendable {
    enum Phase: String { case focus, `break` }
    case schedule(Phase, Date)
    case cancel

    init?(words: [String]) {
        if words == ["cancel"] {
            self = .cancel
            return
        }
        guard words.count == 2, let phase = Phase(rawValue: words[0]), let seconds = UInt32(words[1]) else { return nil }
        self = .schedule(phase, Date(timeIntervalSince1970: Double(seconds)))
    }
}

@MainActor
final class PomodoroReminder {
    static let shared = PomodoroReminder()

    private let store = EKEventStore()
    private let reminderKey = "pomodoroReminderIdentifier"
    private let listKey = "pomodoroReminderListIdentifier"
    private var pending: Task<Void, Never>?

    func apply(_ command: PomodoroReminderCommand, report: @escaping @MainActor (String) -> Void) {
        pending?.cancel()
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: reminderKey)
        if command == .cancel, id == nil { return }
        pending = Task {
            guard !Task.isCancelled else { return }
            do {
                if case .schedule = command, EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
                    _ = try await store.requestFullAccessToReminders()
                }
                guard !Task.isCancelled else { return }
                guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
                    report("Allow OmniWM in System Settings → Privacy & Security → Reminders.")
                    return
                }
                let existing = id.flatMap { store.calendarItem(withIdentifier: $0) as? EKReminder }
                switch command {
                case .cancel:
                    if let existing { try store.remove(existing, commit: true) }
                    defaults.removeObject(forKey: reminderKey)
                case let .schedule(phase, deadline):
                    guard deadline > Date() else { return }
                    guard let list = try reminderList(defaults: defaults) else {
                        report("Enable iCloud Reminders and create a list in the iCloud section of Reminders on your Mac.")
                        return
                    }
                    let reminder = existing ?? EKReminder(eventStore: store)
                    let title = phase == .focus ? "Pomodoro focus session complete" : "Pomodoro break complete"
                    if reminder.title == title, reminder.alarms?.first?.absoluteDate == deadline { return }
                    reminder.calendar = list
                    reminder.title = title
                    reminder.isCompleted = false
                    reminder.dueDateComponents = Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute, .second, .timeZone], from: deadline
                    )
                    reminder.alarms = [EKAlarm(absoluteDate: deadline)]
                    do {
                        try store.save(reminder, commit: true)
                    } catch {
                        reminder.rollback()
                        throw error
                    }
                    defaults.set(reminder.calendarItemIdentifier, forKey: reminderKey)
                }
            } catch {
                if !Task.isCancelled { report(error.localizedDescription) }
            }
        }
    }

    private func reminderList(defaults: UserDefaults) throws -> EKCalendar? {
        // EventKit can expose separate iCloud sources for events and reminders.
        let writable = store.calendars(for: .reminder).filter {
            $0.allowsContentModifications && !$0.source.isDelegate &&
                $0.source.title.caseInsensitiveCompare("iCloud") == .orderedSame
        }
        if let saved = writable.first(where: { $0.calendarIdentifier == defaults.string(forKey: listKey) }) {
            return saved
        }
        let defaultID = store.defaultCalendarForNewReminders()?.calendarIdentifier
        let defaultList = writable.first { $0.calendarIdentifier == defaultID }
        guard let source = (defaultList ?? writable.first)?.source else { return nil }

        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = "OmniWM Pomodoro"
        list.source = source
        do {
            try store.saveCalendar(list, commit: true)
        } catch let error as NSError {
            // Some accounts allow adding reminders to the user's default list only.
            guard let defaultList, error.domain == EKErrorDomain,
                  [EKError.Code.sourceDoesNotAllowCalendarAddDelete, .sourceDoesNotAllowReminders]
                  .contains(where: { $0.rawValue == error.code }) else { throw error }
            return defaultList
        }
        defaults.set(list.calendarIdentifier, forKey: listKey)
        return list
    }
}
