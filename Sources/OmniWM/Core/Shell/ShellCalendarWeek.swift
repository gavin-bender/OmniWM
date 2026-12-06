// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct ShellCalendarWeek: Equatable, Sendable {
    struct Day: Equatable, Sendable {
        let date: String
        let number: Int
        let weekday: String
        let label: String
        let start: Double
        let today: Bool
        var events: [Entry] = []
    }

    struct Entry: Equatable, Sendable {
        var event: ShellCalendarEvent
        let startMinute: Int
        let endMinute: Int
        let startDay: String
        let endDay: String
        let startTime: String
        let endTime: String
    }

    struct Destination: Equatable, Sendable {
        let id: String
        let title: String
        let color: String
    }

    let title: String
    let zone: String
    let hours: [String]
    var days: [Day]
    var destinations: [Destination] = []
    var defaultDestination: String?

    var events: some Sequence<ShellCalendarEvent> {
        days.lazy.flatMap { $0.events.lazy.map(\.event) }
    }

    mutating func applyCardContent(_ labels: [String: ShellCalendarEvent]) {
        for day in days.indices {
            for index in days[day].events.indices {
                let event = days[day].events[index].event
                if let match = labels[event.id], match.title == event.title {
                    days[day].events[index].event.compactTitle = match.compactTitle
                    days[day].events[index].event.compactSymbol = match.compactSymbol
                }
            }
        }
    }

    func write(into writer: inout ShellValueWriter) {
        writer.map(6)
        writer.key("title")
        writer.string(title)
        writer.key("zone")
        writer.string(zone)
        writer.key("hours")
        writer.array(hours.count)
        hours.forEach { writer.string($0) }
        writer.key("destinations")
        writer.array(destinations.count)
        for destination in destinations {
            writer.map(3)
            writer.key("id")
            writer.string(destination.id)
            writer.key("title")
            writer.string(destination.title)
            writer.key("color")
            writer.string(destination.color)
        }
        writer.key("defaultDestination")
        defaultDestination.map { writer.string($0) } ?? writer.null()
        writer.key("days")
        writer.array(days.count)
        for day in days {
            writer.map(7)
            writer.key("date")
            writer.string(day.date)
            writer.key("number")
            writer.number(Double(day.number))
            writer.key("weekday")
            writer.string(day.weekday)
            writer.key("label")
            writer.string(day.label)
            writer.key("start")
            writer.number(day.start)
            writer.key("today")
            writer.bool(day.today)
            writer.key("events")
            writer.array(day.events.count)
            for entry in day.events {
                writer.map(7)
                writer.key("event")
                entry.event.write(into: &writer)
                writer.key("startMinute")
                writer.number(Double(entry.startMinute))
                writer.key("endMinute")
                writer.number(Double(entry.endMinute))
                writer.key("startDay")
                writer.string(entry.startDay)
                writer.key("endDay")
                writer.string(entry.endDay)
                writer.key("startTime")
                writer.string(entry.startTime)
                writer.key("endTime")
                writer.string(entry.endTime)
            }
        }
    }

    static func isoDay(_ date: Date, in calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func minute(_ date: Date, in calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }
}

struct ShellCalendarEdit: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Equatable, Sendable {
        case save, remove, move, undo
    }

    let kind: Kind
    let request: String
    var event: String?
    var title: String?
    var destination: String?
    var location: String?
    var startDay: String?
    var endDay: String?
    var startTime: String?
    var endTime: String?
    var allDay: Bool?

    func interval(in calendar: Calendar) -> DateInterval? {
        guard let first = startDay.flatMap(ShellCalendarDay.init)?.date(in: calendar),
              let last = endDay.flatMap(ShellCalendarDay.init)?.date(in: calendar)
        else { return nil }
        if allDay == true {
            guard last >= first, let end = calendar.date(byAdding: .day, value: 1, to: last) else { return nil }
            return DateInterval(start: first, end: end)
        }
        guard let start = Self.date(first, time: startTime, calendar: calendar),
              let end = Self.date(last, time: endTime, calendar: calendar), end > start
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func date(_ day: Date, time: String?, calendar: Calendar) -> Date? {
        guard let time, time.utf8.count == 5, time.dropFirst(2).first == ":",
              let hour = Int(time.prefix(2)), (0 ... 23).contains(hour),
              let minute = Int(time.suffix(2)), (0 ... 59).contains(minute),
              time == ShellCalendarWeek.clock(hour * 60 + minute)
        else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day, matchingPolicy: .strict)
            .flatMap { calendar.isDate($0, inSameDayAs: day) ? $0 : nil }
    }
}

struct ShellCalendarEditResult: Equatable, Sendable {
    let request: String
    var error: String?
    var undo: String?

    func write(into writer: inout ShellValueWriter) {
        writer.map(3)
        writer.key("request")
        writer.string(request)
        writer.key("error")
        error.map { writer.string($0) } ?? writer.null()
        writer.key("undo")
        undo.map { writer.string($0) } ?? writer.null()
    }
}
