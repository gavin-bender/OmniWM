// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import EventKit
@testable import OmniWM
import OmniWMScriptHost
import OmniWMShellCore
import XCTest

@MainActor
final class CalendarControllerTests: XCTestCase {
    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(Calendar.autoupdatingCurrent.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: 9
        )))
    }

    private func event(_ id: String, start: Double, allDay: Bool = false) -> ShellCalendarEvent {
        ShellCalendarEvent(
            id: id, title: "Standup \(id)", calendar: "Work", color: "#FF9500", start: start,
            end: start + (allDay ? 86400 : 1800), allDay: allDay, location: nil, time: "9:30 AM", day: "Today"
        )
    }

    private func month() -> ShellCalendarMonth {
        ShellCalendarMonth(
            title: "October 2026", year: 2026, month: 10, days: 31, offset: 4, today: 8,
            weekdays: ["S", "M", "T", "W", "T", "F", "S"], marked: [8, 9]
        )
    }

    func testCalendarCommandsParse() {
        XCTAssertEqual(ShellAction("calendar authorize"), .calendar(.authorize))
        XCTAssertEqual(ShellAction("calendar open"), .calendar(.open(event: nil)))
        XCTAssertEqual(ShellAction("calendar open abc@123"), .calendar(.open(event: "abc@123")))
        XCTAssertEqual(ShellAction("calendar month previous"), .calendar(.month(delta: -1)))
        XCTAssertEqual(ShellAction("calendar month today"), .calendar(.month(delta: 0)))
        XCTAssertEqual(ShellAction("calendar week next"), .calendar(.week(delta: 1)))
        XCTAssertNil(ShellAction("calendar month later"))
        XCTAssertNil(ShellAction("calendar delete"))
        guard case let .calendar(.edit(edit)) = ShellAction(#"calendar edit {"kind":"save","request":"test","title":"Two  spaces"}"#) else {
            return XCTFail("Calendar editing must accept structured input")
        }
        XCTAssertEqual(edit.title, "Two  spaces")
    }

    func testWeekClipsAnOvernightEventAtTheLocalDayBoundary() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Detroit"))
        calendar.firstWeekday = 2
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 13)))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23)))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 3)))
        let overnight = ShellCalendarEvent(
            id: "overnight", title: "Overnight", calendar: "Work", color: "#FF9500",
            start: start.timeIntervalSince1970, end: end.timeIntervalSince1970,
            allDay: false, location: nil, time: "11 PM", day: "Saturday"
        )
        let reader = CalendarReader(operations: .init(
            eventAccess: { .fullAccess }, reminderAccess: { .denied },
            events: { _ in [overnight] }, reminders: { _ in ShellReminders(access: "denied") }, saveReminder: { _ in }
        ))
        let reading = await reader.read(monthOffset: 0, now: now, calendar: calendar)
        let week = try XCTUnwrap(reading.calendar.week)
        XCTAssertEqual(week.hours.count, 24)
        XCTAssertEqual(week.hours.first, "12 AM")
        XCTAssertEqual(week.hours.dropFirst(12).first, "12 PM")
        XCTAssertEqual(week.hours.last, "11 PM")
        XCTAssertEqual(week.days.map(\.date), [
            "2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"
        ])
        XCTAssertTrue(week.days[6].today)
        let saturday = try XCTUnwrap(week.days[5].events.first)
        XCTAssertEqual(saturday.startMinute, 23 * 60)
        XCTAssertEqual(saturday.endMinute, 1440)
        let sunday = try XCTUnwrap(week.days[6].events.first)
        XCTAssertEqual(sunday.startMinute, 0)
        XCTAssertEqual(sunday.endMinute, 3 * 60)
        XCTAssertEqual(sunday.startDay, "2026-10-31")
    }

    func testDraggingAnEmptySlotPrefillsTheEditorAndOnlySavingSendsAnEdit() async throws {
        let reader = CalendarReader(operations: .init(
            eventAccess: { .denied }, reminderAccess: { .denied },
            events: { _ in [] }, reminders: { _ in ShellReminders(access: "denied") }, saveReminder: { _ in }
        ))
        let now = try date(2026, 12, 4)
        let reading = await reader.read(monthOffset: 0, now: now)
        var week = try XCTUnwrap(reading.calendar.week)
        week.destinations = [.init(id: "work", title: "Work", color: "#FF9500")]
        let day = try XCTUnwrap(week.days.first { $0.today })
        let widget = try ShellRenderedWidget("calendar")
        widget.set("seconds") { $0.number(now.timeIntervalSince1970) }
        widget.set("calendar") { ShellCalendar(access: "full", week: week).write(into: &$0) }
        widget.render(ShellBarData())
        let initial = widget.renderPopout()
        XCTAssertFalse(initial.contains { widget.text.string($0.content.help) == "New Event" })
        widget.layoutPopout()
        let surface = widget.surface
        let slot = try XCTUnwrap(surface.layout.core.elements {
            widget.text.string($0.help) == day.label + " · 10:00 AM" && $0.gestureAction != 0
        }.first)
        let frame = CGRect(surface.layout.core.absoluteFrame(of: slot))
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let finish = CGPoint(x: point.x, y: point.y + 36)
        surface.press(at: point, timestamp: 0)
        surface.drag(to: CGPoint(x: point.x, y: point.y + 9), screen: .zero, timestamp: 0.01)
        surface.drag(to: finish, screen: .zero, timestamp: 0.02)
        surface.release(at: finish, timestamp: 0.03)
        XCTAssertEqual(widget.events.map(\.event.phase), [.began, .changed, .ended])
        for click in widget.events {
            XCTAssertEqual(widget.invoke(click.action, view: OMNI_VIEW_POPOUT, event: click.event), [])
        }
        let draft = widget.renderPopout()
        let fields = draft.filter { $0.kind == .input }
        XCTAssertTrue(fields.contains { widget.text.string($0.content.text) == "10:00 AM" })
        let endTime = try XCTUnwrap(fields.first { widget.text.string($0.content.help) == "End time (AM/PM)" })
        XCTAssertEqual(widget.text.string(endTime.content.text), "11:00 AM")
        let title = try XCTUnwrap(fields.first { widget.text.string($0.content.help) == "Title" })
        var change = ShellEvent()
        change.text = "Planning  session"
        widget.invoke(title.content.action, view: OMNI_VIEW_POPOUT, event: change)
        change.text = "1:30 pm"
        widget.invoke(endTime.content.action, view: OMNI_VIEW_POPOUT, event: change)
        let save = try XCTUnwrap(widget.renderPopout().first { widget.text.string($0.content.help) == "Save" })
        let commands = widget.invoke(save.content.action, view: OMNI_VIEW_POPOUT)
        guard case let .calendar(.edit(edit)) = commands.first.flatMap(ShellAction.init) else {
            return XCTFail("Saving should send one calendar edit")
        }
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(edit.title, "Planning  session")
        XCTAssertEqual(edit.startDay, day.date)
        XCTAssertEqual(edit.startTime, "10:00")
        XCTAssertEqual(edit.endTime, "13:30")
        XCTAssertEqual(edit.destination, "work")
    }

    func testWeekGridRetainsItsLayersWhileScrollingHoveringAndOpeningDetails() throws {
        let event = ShellCalendarEvent(
            id: "long", title: "Planning the next flight software integration and reviewing the test results",
            compactTitle: "Dev", calendar: "Work", color: "#FF9500", start: 0, end: 3600, allDay: false,
            location: nil, time: "11 AM", day: "Friday"
        )
        let entry = ShellCalendarWeek.Entry(
            event: event, startMinute: 660, endMinute: 720, startDay: "2026-12-04", endDay: "2026-12-04",
            startTime: "11:00", endTime: "12:00"
        )
        let adjacent = ShellCalendarEvent(
            id: "adjacent", title: "Lunch with flight team", calendar: "Personal", color: "#62754D",
            start: 900, end: 2700,
            allDay: false, location: nil, time: "11:15 AM", day: "Friday"
        )
        let overlap = ShellCalendarWeek.Entry(
            event: adjacent, startMinute: 675, endMinute: 705, startDay: "2026-12-04", endDay: "2026-12-04",
            startTime: "11:15", endTime: "11:45"
        )
        let day = ShellCalendarWeek.Day(
            date: "2026-12-04", number: 4, weekday: "Fri", label: "Friday, Dec 4", start: 0, today: true,
            events: [entry, overlap]
        )
        let week = ShellCalendarWeek(title: "Nov 30 – Dec 6", zone: "EST", hours: [], days: [day])
        let widget = try ShellRenderedWidget("calendar")
        let now = try XCTUnwrap(Calendar.current.date(bySettingHour: 11, minute: 30, second: 0, of: Date()))
        widget.set("seconds") { $0.number(now.timeIntervalSince1970) }
        widget.set("calendar") { ShellCalendar(access: "full", week: week).write(into: &$0) }
        widget.render(ShellBarData())
        widget.layoutPopout()
        let surface = widget.surface
        let scroll = try XCTUnwrap(surface.layout.handle(forKey: "week-scroll"))
        let cardKey = event.id + "@" + day.date
        let bodyKey = "body-" + cardKey
        let card = try XCTUnwrap(surface.layout.handle(forKey: cardKey))
        let body = try XCTUnwrap(surface.layout.handle(forKey: bodyKey))
        let nowLine = try XCTUnwrap(surface.layout.handle(forKey: "week-now-line"))
        let frame = CGRect(surface.layout.core.absoluteFrame(of: card))
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 324)
        let momentum = ShellEvent(button: .none, dy: -100, precise: true, kind: .scroll, momentum: .changed)
        XCTAssertTrue(surface.scroll(at: CGPoint(x: frame.midX, y: frame.midY), event: momentum,
                                     content: CGPoint(x: 0, y: 8.25)))
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 332.25)
        let neighborKey = adjacent.id + "@" + day.date
        let neighbor = try XCTUnwrap(surface.layout.handle(forKey: neighborKey))
        let neighborBody = try XCTUnwrap(surface.layout.handle(forKey: "body-" + neighborKey))
        let neighborFrame = CGRect(surface.layout.core.absoluteFrame(of: neighbor))

        func visibleCardOrder() -> [ElementHandle] {
            surface.layout.core.elements { _ in true }.filter { $0 == nowLine || $0 == card || $0 == neighbor }
        }

        func showsTitle(_ title: String) -> Bool {
            surface.layout.core.elements { widget.text.string($0.text) == title }.first != nil
        }

        XCTAssertTrue(showsTitle("Dev"))
        XCTAssertEqual(visibleCardOrder(), [nowLine, neighbor, card])
        let lineFrame = CGRect(surface.layout.core.absoluteFrame(of: nowLine))
        XCTAssertEqual(surface.element(at: CGPoint(x: frame.midX, y: lineFrame.midY)) { $0.hoverAction != 0 }, card)
        let action = surface.layout.core.content(of: card).hoverAction
        XCTAssertNotEqual(action, 0)
        widget.invoke(action, view: OMNI_VIEW_POPOUT, event: ShellEvent(phase: .began, kind: .hover))
        widget.layoutPopout()
        let expandedFrame = CGRect(surface.layout.core.absoluteFrame(of: body))
        let timeline = CGRect(surface.layout.core.absoluteFrame(of: scroll))
        XCTAssertTrue(showsTitle(event.title))
        XCTAssertEqual(surface.layout.handle(forKey: bodyKey), body)
        XCTAssertGreaterThan(expandedFrame.width, frame.width)
        XCTAssertEqual(expandedFrame.minX, timeline.minX + 2, accuracy: 0.01)
        XCTAssertEqual(CGRect(surface.layout.core.absoluteFrame(of: card)).width, frame.width)
        XCTAssertEqual(CGRect(surface.layout.core.absoluteFrame(of: neighbor)), neighborFrame)
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 332.25)
        XCTAssertEqual(visibleCardOrder(), [nowLine, card, neighbor])
        XCTAssertEqual(surface.layout.core.content(of: neighbor).hoverDelay, 0)

        widget.invoke(surface.layout.core.content(of: card).hoverAction,
                      view: OMNI_VIEW_POPOUT, event: ShellEvent(phase: .ended, kind: .hover))
        widget.layoutPopout()
        XCTAssertEqual(visibleCardOrder(), [nowLine, card, neighbor])
        XCTAssertTrue(showsTitle("Dev"))
        XCTAssertEqual(surface.layout.handle(forKey: bodyKey), body)
        XCTAssertEqual(CGRect(surface.layout.core.absoluteFrame(of: body)).width, frame.width)

        widget.invoke(surface.layout.core.content(of: neighbor).hoverAction,
                      view: OMNI_VIEW_POPOUT, event: ShellEvent(phase: .began, kind: .hover))
        widget.layoutPopout()
        let expandedNeighbor = CGRect(surface.layout.core.absoluteFrame(of: neighborBody))
        XCTAssertEqual(visibleCardOrder(), [nowLine, neighbor, card])
        XCTAssertGreaterThan(expandedNeighbor.width, neighborFrame.width)
        XCTAssertEqual(expandedNeighbor.midX, neighborFrame.midX, accuracy: 0.01)
        XCTAssertEqual(CGRect(surface.layout.core.absoluteFrame(of: neighbor)), neighborFrame)
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 332.25)

        widget.invoke(surface.layout.core.content(of: neighbor).action, view: OMNI_VIEW_POPOUT)
        widget.layoutPopout()
        XCTAssertTrue(showsTitle("2026-12-04 · 11:15 AM – 11:45 AM"))
        let close = try XCTUnwrap(surface.layout.core.elements { widget.text.string($0.help) == "Close" }.first)
        XCTAssertEqual(surface.layout.handle(forKey: "week-scroll"), scroll)
        XCTAssertEqual(surface.layout.handle(forKey: bodyKey), body)
        XCTAssertEqual(surface.layout.handle(forKey: "body-" + neighborKey), neighborBody)
        XCTAssertEqual(surface.layout.handle(forKey: "week-now-line"), nowLine)
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 332.25)

        widget.invoke(surface.layout.core.content(of: close).action, view: OMNI_VIEW_POPOUT)
        widget.layoutPopout()
        XCTAssertEqual(surface.layout.handle(forKey: bodyKey), body)
        XCTAssertEqual(surface.layout.handle(forKey: "body-" + neighborKey), neighborBody)
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 332.25)
    }

    func testWeekSwipesNavigateWithoutReplacingVerticalScrollOrTouchTaps() throws {
        let day = ShellCalendarWeek.Day(
            date: "2026-12-04", number: 4, weekday: "Fri", label: "Friday", start: 0, today: false
        )
        let week = ShellCalendarWeek(
            title: "Nov 30 – Dec 6", zone: "EST", hours: [], days: [day],
            destinations: [.init(id: "work", title: "Work", color: "#FF9500")]
        )
        let widget = try ShellRenderedWidget("calendar")
        widget.set("calendar") { ShellCalendar(access: "full", week: week).write(into: &$0) }
        widget.render(ShellBarData())
        widget.layoutPopout()
        let surface = widget.surface
        let scroll = try XCTUnwrap(surface.layout.handle(forKey: "week-scroll"))
        let slot = try XCTUnwrap(surface.layout.core.elements {
            widget.text.string($0.help) == "Friday · 10:00 AM"
        }.first)
        let frame = CGRect(surface.layout.core.absoluteFrame(of: slot))
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var timestamp: TimeInterval = 0

        func wheel(_ phase: ShellEvent.Phase?, x: Double = 0, y: Double = 0,
                   momentum: ShellEvent.Momentum = .none) {
            timestamp += 0.01
            let event = ShellEvent(button: .none, dx: x, dy: y, precise: true, phase: phase,
                                   kind: .scroll, momentum: momentum)
            XCTAssertTrue(surface.scroll(at: point, event: event, content: CGPoint(x: x, y: y), timestamp: timestamp))
        }
        func commands() -> [String] {
            let captured = widget.events
            widget.events.removeAll()
            return captured.flatMap { widget.invoke($0.action, view: OMNI_VIEW_POPOUT, event: $0.event) }
        }

        wheel(.began)
        wheel(.changed, x: 36, y: 3)
        wheel(.changed, x: 30, y: 2)
        wheel(.ended)
        wheel(nil, y: 20, momentum: .changed)
        XCTAssertEqual(commands(), ["calendar week next"])
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 324)

        wheel(.began)
        wheel(.changed, x: -68)
        wheel(.ended)
        XCTAssertEqual(commands(), ["calendar week previous"])

        wheel(.began)
        wheel(.changed, x: 1, y: 12)
        wheel(.ended)
        wheel(nil, y: 8, momentum: .changed)
        XCTAssertEqual(surface.layout.core.scrollOffset(of: scroll), 344)
        XCTAssertTrue(commands().isEmpty)

        wheel(.began)
        wheel(.changed, x: 25)
        wheel(.ended)
        XCTAssertTrue(commands().isEmpty)

        XCTAssertTrue(surface.beginDirectTouch(at: point, timestamp: 1))
        let finish = CGPoint(x: point.x - 63, y: point.y)
        surface.updateDirectTouch(at: finish, phase: .changed, timestamp: 1.1)
        surface.updateDirectTouch(at: nil, phase: .ended, timestamp: 1.2)
        XCTAssertEqual(commands(), ["calendar week next"])

        XCTAssertTrue(surface.beginDirectTouch(at: point, timestamp: 2))
        surface.updateDirectTouch(at: point, phase: .ended, timestamp: 2.1)
        XCTAssertTrue(commands().isEmpty)
        XCTAssertTrue(widget.renderPopout().contains { widget.text.string($0.content.text) == "New Event" })
    }

    func testCompactWeekFitsLabelsAndUsesEventSymbolsForTinyCards() throws {
        let date = "2026-12-04"
        func entry(_ id: String, _ title: String, _ start: Int, _ end: Int, symbol: String? = nil) -> ShellCalendarWeek.Entry {
            let event = ShellCalendarEvent(
                id: id, title: title, calendar: "Work", color: "#FF9500", start: 0, end: 0,
                allDay: false, location: nil, time: "", day: "", compactSymbol: symbol
            )
            return ShellCalendarWeek.Entry(
                event: event, startMinute: start, endMinute: end, startDay: date, endDay: date,
                startTime: "", endTime: ""
            )
        }
        let day = ShellCalendarWeek.Day(date: date, number: 4, weekday: "Fri", label: "Friday", start: 0, today: false,
                                        events: [
                                            entry("design", "Design Review", 540, 600),
                                            entry("class", "EECS 280 — Programming and Data Structures", 615, 645),
                                            entry("gym", "Morning workout", 660, 720, symbol: "dumbbell"),
                                            entry("meal", "Lunch with friends", 660, 720, symbol: "fork.knife"),
                                            entry("study", "Library study group", 660, 720, symbol: "book.closed"),
                                            entry("office", "EECS 280 — Office Hours in the Learning Center", 735, 765)
                                        ])
        let widget = try ShellRenderedWidget("calendar")
        let week = ShellCalendarWeek(title: "Nov 30 – Dec 6", zone: "EST", hours: [], days: [day])
        widget.set("calendar") { ShellCalendar(access: "full", week: week).write(into: &$0) }
        widget.render(ShellBarData())
        let collapsed = widget.renderPopout()
        let design = try XCTUnwrap(collapsed.first { widget.text.string($0.content.text) == "Design Review" })
        XCTAssertEqual(design.content.lines, 2)
        XCTAssertTrue(collapsed.contains { widget.text.string($0.content.text) == "EECS 280" })
        XCTAssertTrue(collapsed.contains {
            let label = widget.text.string($0.content.text)
            return label == "280 OH" || label == "EECS 280 OH"
        })
        let symbols = collapsed.filter { $0.kind == .symbol }.map { widget.text.string($0.content.text) }
        for symbol in ["dumbbell", "fork.knife", "book.closed"] { XCTAssertTrue(symbols.contains(symbol)) }
        XCTAssertFalse(collapsed.contains { widget.text.string($0.content.text) == "Morning workout" })

        widget.layoutPopout()
        let surface = widget.surface
        let card = try XCTUnwrap(surface.layout.handle(forKey: "gym@" + date))
        widget.invoke(surface.layout.core.content(of: card).hoverAction,
                      view: OMNI_VIEW_POPOUT, event: ShellEvent(phase: .began, kind: .hover))
        XCTAssertTrue(widget.renderPopout().contains { widget.text.string($0.content.text) == "Morning workout" })
    }

    func testTheMonthGridFollowsTheCalendarsFirstWeekday() async throws {
        let reader = CalendarReader()
        let now = try date(2026, 10, 8)
        for firstWeekday in [1, 2] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "en_US_POSIX")
            calendar.timeZone = .autoupdatingCurrent
            calendar.firstWeekday = firstWeekday
            let cases = [
                (0, (2026, 10, 31, 8, firstWeekday == 1 ? 4 : 3)),
                (4, (2027, 2, 28, 0, firstWeekday == 1 ? 1 : 0))
            ]
            for (offset, expected) in cases {
                let reading = await reader.read(monthOffset: offset, now: now, calendar: calendar)
                let month = try XCTUnwrap(reading.calendar.month)
                XCTAssertEqual(month.year, expected.0)
                XCTAssertEqual(month.month, expected.1)
                XCTAssertEqual(month.days, expected.2)
                XCTAssertEqual(month.today, expected.3)
                XCTAssertEqual(month.offset, expected.4, "first weekday \(firstWeekday), offset \(offset)")
                XCTAssertEqual(month.weekdays.first, firstWeekday == 1 ? "S" : "M")
                XCTAssertEqual(month.weekdays.count, 7)
            }
        }
        let reading = await reader.read(monthOffset: 0, now: now)
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            XCTAssertTrue(reading.calendar.events.isEmpty)
            XCTAssertEqual(reading.calendar.month?.marked, [])
        }
    }

    func testTheControllerReadsOnlyWhileListenedTo() async {
        let controller = CalendarController()
        var changes: [ShellCalendar?] = []
        await withCheckedContinuation { continuation in
            controller.onChange = { calendar in
                changes.append(calendar)
                if changes.count == 1 {
                    continuation.resume()
                }
            }
            controller.setListening(true)
        }
        XCTAssertNotNil(changes.first??.month)
        XCTAssertEqual(controller.calendar, changes.first ?? nil)
        controller.setListening(false)
        XCTAssertNil(controller.calendar)
        XCTAssertEqual(changes.count, 2)
    }

    func testTheFeedListensToTheCalendarOnlyWhileItIsRead() {
        let calendar = CalendarController()
        let feed = ShellDataFeed(calendar: calendar, deliver: { _ in })
        feed.start()
        feed.setDemand(ShellDataKey.calendar.bit, cadence: .of([(ShellDataKey.calendar.bit, nil)]))
        XCTAssertNotNil(calendar.onChange)
        feed.setDemand(ShellDataKey.clock.bit, cadence: .of([(ShellDataKey.clock.bit, nil)]))
        XCTAssertNil(calendar.onChange)
        XCTAssertNil(feed.current.calendar)
        feed.stop()
    }

    func testThePopoutAgendaSkipsEventsThatHaveEnded() throws {
        let widget = try ShellRenderedWidget("calendar")
        let now = 1_000_000.0
        let ended = (0 ..< 6).map { event("old\($0)", start: now - 7200 + Double($0) * 60) }
        let live = ShellCalendarEvent(
            id: "live", title: "Standup live", calendar: "Work", color: "#FF9500", start: now - 600, end: now + 1200,
            allDay: false, location: nil, time: "9:30 AM", day: "Today"
        )
        widget.set("calendar") {
            ShellCalendar(
                access: "full",
                events: ended + [live, self.event("next", start: now + 600)],
                month: self.month()
            )
            .write(into: &$0)
        }
        let none = "No upcoming events"
        widget.set("seconds") { $0.number(now) }
        _ = widget.renderPopout()
        let open = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(open.contains("Standup live"))
        XCTAssertTrue(open.contains("Standup next"))
        XCTAssertFalse(open.contains("Standup old0"))
        XCTAssertFalse(open.contains(none))

        widget.set("seconds") { $0.number(now + 3600) }
        _ = widget.renderPopout()
        let later = widget.strings(OMNI_VIEW_POPOUT)
        XCTAssertTrue(later.contains(none))
        XCTAssertFalse(later.contains("Standup next"))
    }

    func testTheCalendarWidgetCountsDownAndOffersAccessByState() throws {
        let widget = try ShellRenderedWidget("calendar")
        let now = 1_000_000.0
        let countdown = 12.0
        widget.set("seconds") { $0.number(now) }
        let data = { (access: String, events: [ShellCalendarEvent]) in
            widget
                .set("calendar") { ShellCalendar(access: access, events: events, month: self.month()).write(into: &$0) }
        }
        data("full", [event("a", start: now - 3600, allDay: true), event("b", start: now + countdown * 60 - 30)])
        widget.render(ShellBarData())
        XCTAssertTrue(widget.strings().contains("Standup b"))
        XCTAssertTrue(widget.strings().contains("In \(Int(countdown)) min"))
        let actions = Set(widget.renderPopout().map { widget.text.string($0.content.action) })
        XCTAssertTrue(actions.isSuperset(of: [
            "calendar open a", "calendar open b", "calendar open", "calendar month previous", "calendar month next",
            "calendar month today"
        ]))
        XCTAssertTrue(widget.strings(OMNI_VIEW_POPOUT).contains("31"))

        data("full", [event("c", start: 1_000_000 + 13 * 3600)])
        widget.render(ShellBarData())
        XCTAssertFalse(widget.strings().contains("Standup c"))

        data("notDetermined", [])
        XCTAssertTrue(
            widget.renderPopout().map { widget.text.string($0.content.action) }
                .contains("calendar authorize")
        )
        data("denied", [])
        XCTAssertTrue(widget.renderPopout().map { widget.text.string($0.content.action) }.contains("calendar settings"))
    }
}
