// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import EventKit

@MainActor
final class CalendarController {
    private static let notifications: [Notification.Name] = [
        .EKEventStoreChanged,
        .NSCalendarDayChanged,
        .NSSystemClockDidChange,
        .NSSystemTimeZoneDidChange,
        NSLocale.currentLocaleDidChangeNotification
    ]

    private let summarizeEvent: @MainActor (String, Int) async -> String?
    private let chooseEventSymbol: @MainActor (String) async -> String?
    private struct TitleRequest {
        let title: String
        let width: Int
        let task: Task<Void, Never>
    }

    private struct WeekCardRequest: Equatable {
        struct Key: Hashable {
            let id: String
            let isSymbol: Bool
        }

        let key: Key
        let title: String
        let width: Int?
    }

    private var titleRequests: [String: TitleRequest] = [:]
    private var weekCardRequests: [WeekCardRequest.Key: WeekCardRequest] = [:]
    private var weekCardWork: (request: WeekCardRequest, task: Task<Void, Never>)?
    private let reader: CalendarReader
    private var listening = false
    private var remindersListening = false
    private var remindersVersion = 0
    private var remindersTask: Task<Void, Never>?
    private var remindersActionError: String?
    private var monthOffset = 0
    private var weekOffset = 0
    private var editResult: ShellCalendarEditResult?
    private var version = 0
    private var observers: [NSObjectProtocol] = []
    private var links: [String: URL] = [:]
    private(set) var calendar: ShellCalendar?
    var onChange: (@MainActor (ShellCalendar?) -> Void)?
    private(set) var reminders: ShellReminders?
    private(set) var selectedDay: String?
    var onRemindersChange: (@MainActor (ShellReminders?) -> Void)?

    init(
        reader: CalendarReader = CalendarReader(),
        chooseEventSymbol: @escaping @MainActor (String) async -> String? = MediaBarTitle.chooseCalendarSymbol,
        summarizeEvent: @escaping @MainActor (String, Int) async -> String? = MediaBarTitle.summarizeEvent
    ) {
        self.chooseEventSymbol = chooseEventSymbol
        self.summarizeEvent = summarizeEvent
        self.reader = reader
    }

    func setListening(_ listening: Bool) {
        guard self.listening != listening else { return }
        self.listening = listening
        if !listening {
            version += 1
            monthOffset = 0
            weekOffset = 0
            editResult = nil
            links = [:]
            publish(nil)
        }
        updateListening()
        if listening { refresh() }
    }

    func setRemindersListening(_ listening: Bool) {
        guard remindersListening != listening else { return }
        remindersListening = listening
        if !listening {
            remindersVersion += 1
            remindersTask?.cancel()
            publishReminders(nil)
        }
        updateListening()
        if listening { refreshReminders() }
    }

    func perform(_ command: ShellRemindersCommand) {
        let selectedDay = selectedDay
        Task { [reader] in
            let result: ShellReminderResult
            switch command {
            case .authorize:
                result = await reader.requestReminderAccess()
            case let .complete(id):
                result = await reader.completeReminder(id)
            case let .add(text):
                result = await reader.addReminder(text, selectedDay: selectedDay, now: Date())
            case .settings:
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            remindersActionError = result.error
            if let error = result.error { Log.shell.error("Reminders action failed: \(error)") }
            if var snapshot = reminders {
                snapshot.error = result.error
                publishReminders(snapshot)
            }
            refreshReminders()
            refresh()
        }
    }

    private func updateListening() {
        guard listening || remindersListening else {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            return
        }
        guard observers.isEmpty else { return }
        observers = Self.notifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.refreshReminders()
                }
            }
        }
    }

    private func refreshReminders() {
        guard remindersListening else { return }
        remindersVersion += 1
        startRemindersRead()
    }

    private func startRemindersRead() {
        guard remindersListening, remindersTask == nil else { return }
        let version = remindersVersion
        remindersTask = Task { [reader] in
            var snapshot = await reader.readReminders()
            let cancelled = Task.isCancelled
            remindersTask = nil
            guard remindersListening else { return }
            if cancelled || version != remindersVersion {
                startRemindersRead()
                return
            }
            if snapshot.error == nil { snapshot.error = remindersActionError }
            publishReminders(snapshot)
        }
    }

    private func publishReminders(_ reminders: ShellReminders?) {
        guard reminders != self.reminders else { return }
        self.reminders = reminders
        onRemindersChange?(reminders)
    }

    func perform(_ command: ShellCalendarCommand) {
        switch command {
        case let .fitTitle(id, width):
            fitTitle(id, width: width)
        case let .fitWeekTitle(id, width):
            requestWeekCardContent(id, width: width)
        case let .pickWeekSymbol(id):
            requestWeekCardContent(id, width: nil)
        case .authorize:
            Task { [reader] in
                await reader.requestAccess()
                self.refresh()
            }
        case .settings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                NSWorkspace.shared.open(url)
            }
        case let .open(event):
            if let event, let url = links[event] {
                NSWorkspace.shared.open(url)
            } else if let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
                NSWorkspace.shared.openApplication(at: calendar, configuration: NSWorkspace.OpenConfiguration())
            }
        case let .month(delta):
            monthOffset = delta == 0 ? 0 : monthOffset + delta
            if delta == 0 { selectedDay = nil }
            refresh()
        case let .week(delta):
            weekOffset = delta == 0 ? 0 : weekOffset + delta
            refresh()
        case let .day(day):
            guard ShellCalendarDay(day) != nil else { return }
            selectedDay = day
            monthOffset = 0
            refresh()
        case let .edit(edit):
            Task {
                let result = await reader.performEdit(edit)
                guard listening else { return }
                editResult = result
                refresh()
            }
        }
    }

    private func fitTitle(_ id: String, width: Int) {
        guard let event = calendar?.events.first(where: { $0.id == id }), !event.allDay else { return }
        if let pending = titleRequests[id], pending.title == event.title, pending.width <= width { return }
        titleRequests[id]?.task.cancel()
        let task = Task { [weak self, summarizeEvent] in
            let label = await summarizeEvent(event.title, width)
            guard !Task.isCancelled, let self else { return }
            titleRequests[id] = nil
            guard let label, var snapshot = calendar,
                  let index = snapshot.events.firstIndex(where: { $0.id == id && $0.title == event.title })
            else { return }
            snapshot.events[index].compactTitle = label
            publish(snapshot)
        }
        titleRequests[id] = TitleRequest(title: event.title, width: width, task: task)
    }

    private func requestWeekCardContent(_ id: String, width: Int?) {
        guard let event = calendar?.week?.events.first(where: { $0.id == id }), !event.title.isEmpty else { return }
        if width == nil, event.compactSymbol != nil { return }
        let key = WeekCardRequest.Key(id: id, isSymbol: width == nil)
        if let pending = weekCardRequests[key], pending.title == event.title,
           (pending.width ?? 0) <= (width ?? 0)
        { return }
        weekCardRequests[key] = WeekCardRequest(key: key, title: event.title, width: width)
        if let work = weekCardWork, work.request.key == key { work.task.cancel() }
        startWeekCardRequest()
    }

    private func startWeekCardRequest() {
        guard weekCardWork == nil, let request = weekCardRequests.values.first else { return }
        let task = Task { [weak self, summarizeEvent, chooseEventSymbol] in
            let value = if let width = request.width {
                await summarizeEvent(request.title, width)
            } else {
                await chooseEventSymbol(request.title)
            }
            guard let self else { return }
            weekCardWork = nil
            if !Task.isCancelled { finishWeekCardRequest(request, value: value) }
            startWeekCardRequest()
        }
        weekCardWork = (request, task)
    }

    private func finishWeekCardRequest(_ request: WeekCardRequest, value: String?) {
        guard weekCardRequests[request.key] == request else { return }
        weekCardRequests[request.key] = nil
        guard let value, var snapshot = calendar,
              var event = snapshot.week?.events.first(where: { $0.id == request.key.id && $0.title == request.title })
        else { return }
        if request.key.isSymbol { event.compactSymbol = value } else { event.compactTitle = value }
        snapshot.week?.applyCardContent([event.id: event])
        publish(snapshot)
    }

    private func refresh() {
        guard listening else { return }
        version += 1
        let version = version
        let offset = monthOffset
        let weekOffset = weekOffset
        let selectedDay = selectedDay
        Task { [reader] in
            var reading = await reader.read(
                monthOffset: offset, now: Date(), selectedDay: selectedDay, weekOffset: weekOffset
            )
            guard version == self.version, self.listening else { return }
            reading.calendar.editResult = editResult
            if reading.calendar.reminders?.error == nil { reading.calendar.reminders?.error = remindersActionError }
            self.links = reading.links
            let previous = Dictionary((calendar?.events ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in reading.calendar.events.indices {
                let event = reading.calendar.events[index]
                if let cached = previous[event.id], cached.title == event.title {
                    reading.calendar.events[index].compactTitle = cached.compactTitle
                }
            }
            if let oldWeek = calendar?.week {
                let labeled = oldWeek.events.filter { $0.compactTitle != nil || $0.compactSymbol != nil }
                let content = Dictionary(labeled.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                reading.calendar.week?.applyCardContent(content)
            }
            self.publish(reading.calendar)
        }
    }

    private func publish(_ calendar: ShellCalendar?) {
        guard calendar != self.calendar else { return }
        for (id, request) in titleRequests where calendar?.events.contains(where: { $0.id == id && $0.title == request.title }) != true {
            request.task.cancel()
            titleRequests[id] = nil
        }
        if !weekCardRequests.isEmpty {
            let events = calendar?.week.map { week in
                Dictionary(week.events.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            } ?? [:]
            weekCardRequests = weekCardRequests.filter { events[$0.key.id] == $0.value.title }
        }
        if let work = weekCardWork, weekCardRequests[work.request.key] != work.request {
            work.task.cancel()
        }
        self.calendar = calendar
        onChange?(calendar)
    }
}

actor CalendarReader {
    struct Reading: Sendable {
        var calendar: ShellCalendar
        let links: [String: URL]
    }

    private static let agendaDays = 7
    private static let agendaLimit = 100

    let store = EKEventStore()
    private let operations: Operations?
    var lastWeekMove: WeekMove?

    init(operations: Operations? = nil) {
        self.operations = operations
    }

    private struct ReminderFetch {
        let id: UUID
        let token: Any
        let continuation: CheckedContinuation<ShellReminders, Never>
        let day: Bool
    }

    private var reminderFetches: [UUID: ReminderFetch] = [:]

    func requestReminderAccess() async -> ShellReminderResult {
        do {
            let granted = try await store.requestFullAccessToReminders()
            return granted ? .success : ShellReminderResult(
                error: "access_\(Self.name(of: EKEventStore.authorizationStatus(for: .reminder)))"
            )
        } catch {
            return ShellReminderResult(error: "authorize_failed: \(String(error.localizedDescription.prefix(512)))")
        }
    }

    func completeReminder(_ id: String) -> ShellReminderResult {
        ShellReminderResult.complete(id: id, access: EKEventStore.authorizationStatus(for: .reminder)) { id in
            guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw ShellReminderError.missing
            }
            guard reminder.calendar.allowsContentModifications else { throw ShellReminderError.readOnly }
            guard !reminder.isCompleted else { return }
            reminder.isCompleted = true
            do {
                try store.save(reminder, commit: true)
            } catch {
                reminder.rollback()
                throw error
            }
        }
    }

    func addReminder(
        _ text: String, selectedDay: String?, now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> ShellReminderResult {
        let day = selectedDay.flatMap(ShellCalendarDay.init)?.date(in: calendar) ?? now
        let draft = ShellReminderDraft(text, day: day, calendar: calendar)
        let access = operations?.reminderAccess() ?? EKEventStore.authorizationStatus(for: .reminder)
        return ShellReminderResult.add(draft, access: access) { draft in
            if let operations { return try operations.saveReminder(draft) }
            guard let list = store.defaultCalendarForNewReminders() else { throw ShellReminderError.noDefaultList }
            guard list.allowsContentModifications else { throw ShellReminderError.readOnly }
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = draft.title
            reminder.dueDateComponents = draft.due
            try store.save(reminder, commit: true)
        }
    }

    func readReminders(on day: Date? = nil, calendar: Calendar = .autoupdatingCurrent) async -> ShellReminders {
        let status = operations?.reminderAccess() ?? EKEventStore.authorizationStatus(for: .reminder)
        guard status == .fullAccess else { return ShellReminders(access: Self.name(of: status)) }
        let interval = day.flatMap { calendar.dateInterval(of: .day, for: $0) }
        if let operations { return await operations.reminders(interval) }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: ShellReminders(access: "full", error: "cancelled"))
                    return
                }
                if let previous = reminderFetches.values.first(where: { $0.day == (interval != nil) }) {
                    cancelReminderFetch(previous.id)
                }
                let predicate = store.predicateForIncompleteReminders(
                    withDueDateStarting: interval?.start, ending: interval?.end, calendars: nil
                )
                let complete: @Sendable ([EKReminder]?) -> Void = { [weak self] reminders in
                    let snapshot = Self.reminderSnapshot(reminders, interval: interval)
                    Task { await self?.finishReminderFetch(id, snapshot: snapshot) }
                }
                let token = store.fetchReminders(matching: predicate, completion: complete)
                reminderFetches[id] = ReminderFetch(
                    id: id,
                    token: token,
                    continuation: continuation,
                    day: interval != nil
                )
            }
        } onCancel: {
            Task { await self.cancelReminderFetch(id) }
        }
    }

    private func finishReminderFetch(_ id: UUID, snapshot: ShellReminders) {
        guard let pending = reminderFetches.removeValue(forKey: id) else { return }
        let access = Self.name(of: EKEventStore.authorizationStatus(for: .reminder))
        pending.continuation.resume(returning: access == "full" ? snapshot : ShellReminders(access: access))
    }

    private func cancelReminderFetch(_ id: UUID) {
        guard let pending = reminderFetches.removeValue(forKey: id) else { return }
        store.cancelFetchRequest(pending.token)
        pending.continuation.resume(returning: ShellReminders(access: "full", error: "cancelled"))
    }

    private nonisolated static func reminderSnapshot(
        _ reminders: [EKReminder]?,
        interval: DateInterval?
    ) -> ShellReminders {
        guard let reminders else { return ShellReminders(access: "full", error: "read_failed") }
        let calendar = Calendar.autoupdatingCurrent
        let values = reminders.lazy.filter { !$0.isCompleted }.map { reminder in
            let components = reminder.dueDateComponents
            let due = components.flatMap { ($0.calendar ?? calendar).date(from: $0) }
            return ShellReminder(
                id: reminder.calendarItemIdentifier,
                title: reminder.title ?? "",
                list: reminder.calendar.title,
                color: Self.hex(reminder.calendar.cgColor),
                due: due?.timeIntervalSince1970,
                allDay: components.map { $0.hour == nil && $0.minute == nil && $0.second == nil } ?? false,
                priority: reminder.priority,
                canComplete: reminder.calendar.allowsContentModifications
            )
        }
        if let interval {
            let items = values.filter { value in
                value.due
                    .map { $0 >= interval.start.timeIntervalSince1970 && $0 < interval.end.timeIntervalSince1970 } ??
                    false
            }.sorted { $0.precedes($1) }
            return ShellReminders(access: "full", items: items, total: items.count)
        }
        return ShellReminders.bounded(values)
    }

    func requestAccess() async {
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            Log.shell.error("Calendar access was not granted: \(error)")
        }
    }

    func read(
        monthOffset: Int, now: Date, calendar: Calendar = .autoupdatingCurrent, selectedDay: String? = nil,
        weekOffset: Int = 0
    ) async -> Reading {
        let status = operations?.eventAccess() ?? EKEventStore.authorizationStatus(for: .event)
        let day = selectedDay.flatMap(ShellCalendarDay.init)?.date(in: calendar)
        var result = ShellCalendar(access: Self.name(of: status), selectedDay: day == nil ? nil : selectedDay)
        let today = calendar.startOfDay(for: now)
        guard let shown = calendar.date(byAdding: .month, value: monthOffset, to: day ?? today),
              let month = calendar.dateInterval(of: .month, for: shown)
        else {
            return Reading(calendar: result, links: [:])
        }
        var marked: Set<Int> = []
        var links: [String: URL] = [:]
        if status == .fullAccess {
            if let operations { marked = Self.markedDays(operations.events(month), in: month, calendar: calendar) }
            else { marked = markedDays(in: month, calendar: calendar) }
            if let day, let interval = calendar.dateInterval(of: .day, for: day) {
                (result.events, links) = eventValues(in: interval, calendar: calendar)
            } else { (result.events, links) = agenda(from: today, now: now, calendar: calendar) }
        }
        if let week = week(offset: weekOffset, now: now, calendar: calendar, accessible: status == .fullAccess) {
            result.week = week.value
            links.merge(week.links, uniquingKeysWith: { first, _ in first })
        }
        if let day { result.reminders = await readReminders(on: day, calendar: calendar) }
        result.month = Self.month(month, now: now, marked: marked, calendar: calendar)
        return Reading(calendar: result, links: links)
    }

    private func markedDays(in month: DateInterval, calendar: Calendar) -> Set<Int> {
        var marked: Set<Int> = []
        for event in events(from: month.start, to: month.end) {
            var day = max(calendar.startOfDay(for: event.startDate), month.start)
            let until = max(min(event.endDate, month.end), day.addingTimeInterval(1))
            while day < until {
                marked.insert(calendar.component(.day, from: day))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return marked
    }

    private func agenda(
        from today: Date,
        now: Date,
        calendar: Calendar
    ) -> (events: [ShellCalendarEvent], links: [String: URL]) {
        guard let end = calendar.date(byAdding: .day, value: Self.agendaDays, to: today) else { return ([], [:]) }
        return eventValues(
            in: DateInterval(start: today, end: end),
            calendar: calendar,
            now: now,
            limit: Self.agendaLimit
        )
    }

    func eventValues(
        in interval: DateInterval, calendar: Calendar, now: Date? = nil, limit: Int = .max
    ) -> (events: [ShellCalendarEvent], links: [String: URL]) {
        let threshold = now?.timeIntervalSince1970 ?? -.infinity
        if let operations {
            return (Array(operations.events(interval).filter {
                $0.end > interval.start.timeIntervalSince1970 && $0.start < interval.end.timeIntervalSince1970
                    && $0.end > threshold
            }.sorted { $0.start < $1.start }.prefix(limit)), [:])
        }
        let time = Self.clockFormatter("h:mm a", timeZone: calendar.timeZone)
        let dayLabel = DateFormatter()
        dayLabel.dateStyle = .medium
        dayLabel.timeStyle = .none
        dayLabel.doesRelativeDateFormatting = true
        dayLabel.timeZone = calendar.timeZone
        var events: [ShellCalendarEvent] = []
        var links: [String: URL] = [:]
        for event in self.events(from: interval.start, to: interval.end)
            .lazy.filter({ $0.endDate.timeIntervalSince1970 > threshold }).prefix(limit)
        {
            let id = Self.identifier(of: event)
            links[id] = Self.link(to: event)
            events.append(ShellCalendarEvent(
                id: id,
                title: event.title ?? "",
                calendar: event.calendar.title,
                color: Self.hex(event.calendar.cgColor),
                start: event.startDate.timeIntervalSince1970,
                end: event.endDate.timeIntervalSince1970,
                allDay: event.isAllDay,
                location: event.location.flatMap { $0.isEmpty ? nil : $0 },
                time: event.isAllDay ? "" : time.string(from: event.startDate),
                day: dayLabel.string(from: event.startDate),
                calendarID: event.calendar.calendarIdentifier,
                canEdit: Self.canEdit(event),
                recurring: event.hasRecurrenceRules || event.isDetached
            ))
        }
        return (events, links)
    }

    static func clockFormatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    private static func month(
        _ month: DateInterval,
        now: Date,
        marked: Set<Int>,
        calendar: Calendar
    ) -> ShellCalendarMonth {
        let title = DateFormatter()
        title.setLocalizedDateFormatFromTemplate("MMMM y")
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let weekday = calendar.component(.weekday, from: month.start) - 1
        return ShellCalendarMonth(
            title: title.string(from: month.start),
            year: calendar.component(.year, from: month.start),
            month: calendar.component(.month, from: month.start),
            days: calendar.range(of: .day, in: .month, for: month.start)?.count ?? 0,
            offset: (weekday - first + 7) % 7,
            today: month.contains(now) ? calendar.component(.day, from: now) : 0,
            weekdays: Array(symbols[first...] + symbols[..<first]),
            marked: marked.sorted()
        )
    }

    func events(from start: Date, to end: Date) -> [EKEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { event in
                event.status != .canceled
                    && event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined
            }
            .sorted { $0.startDate < $1.startDate }
    }

    nonisolated static func hex(_ color: CGColor?) -> String {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let color = color?.converted(to: space, intent: .defaultIntent, options: nil),
              let components = color.components, components.count >= 3
        else {
            return "#8E8E93"
        }
        let bytes = components.prefix(3).map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    private static func link(to event: EKEvent) -> URL? {
        let item = event.calendarItemIdentifier
        guard event.hasRecurrenceRules else { return URL(string: "ical://ekevent/\(item)?method=show&options=more") }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return URL(string: "ical://ekevent/\(format.string(from: event.startDate))/\(item)?method=show&options=more")
    }
}
