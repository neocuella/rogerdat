import Foundation

/// One subscription's row on the Usage timeline: its current limit window only, from when it began to its
/// reset (a week, or five hours for Claude's session), with what's been used so far, what's expected at the
/// current pace (running out, locked until the reset) and events within it (an early reset, running out).
nonisolated struct UsageTimeline: Sendable {
    enum Cell: Equatable, Sendable {
        /// Use so far (0...1 of the limit, by the end of this stretch), or expected use ahead of now.
        case used(Double), projected(Double)
        /// The limit is reached in this stretch; after it, locked until the reset.
        case runsOut, locked
        /// No current window known (the last one ended and nothing's been read since); or no data at all.
        case newWindow, noData
    }
    enum MarkerKind: Sendable { case reset, earlyReset, ranOut }
    struct Marker: Sendable { var at: Date; var kind: MarkerKind }

    var cells: [Cell]
    var markers: [Marker]
    /// The readout beside the timeline, at most three short lines: what's left now ("99% LEFT"), the forecast
    /// ("~76% AT RESET", "RUNS OUT SUN 07:25"), and when it resets (or, for an old reading, when it was read).
    var lines: [Line]
    var warning: Bool
    /// The window shown: when it began and when it resets (the strip's left and right edges).
    var start: Date
    var end: Date
    /// No window running: nothing used since the last one ended, so the next starts with the next message
    /// (the strip shows the five hours that would follow).
    var notStarted = false

    struct Line: Sendable {
        enum Style: Sendable { case main, warning, dim }
        var text: String
        var style: Style
    }

    /// Pills per window: a week in 6-hour stretches, a 5-hour session in 15-minute ones.
    static func cellCount(_ window: UsageSample.Window) -> Int { window == .week ? 28 : 20 }
    static func length(_ window: UsageSample.Window) -> TimeInterval { window == .week ? 7 * 86_400 : 5 * 3600 }
    var cellLength: TimeInterval { end.timeIntervalSince(start) / Double(max(1, cells.count)) }

    /// An empty row (OpenCode, which has no limits): the next seven days, nothing in them.
    static func empty(now: Date = .now) -> UsageTimeline {
        UsageTimeline(cells: Array(repeating: .noData, count: cellCount(.week)), markers: [], lines: [], warning: false,
                      start: now, end: now.addingTimeInterval(length(.week)))
    }

    /// Builds a row from the readings of one window (weekly, or 5-hour for plans without a weekly limit) and
    /// the current reading. `readAt`: when the current reading came in (said when it's old).
    static func build(samples: [UsageSample], current: UsageWindow?, window: UsageSample.Window,
                      readAt: Date? = nil, now: Date = .now) -> UsageTimeline {
        let length = length(window), count = cellCount(window)
        let percent = current?.current ?? 0
        // The window's reset. A window's reset doesn't move, but between sessions (and now and then within
        // one) the providers report "five hours from now", so a reading's reset can be later than the real
        // one: the earliest reset still ahead, among this window's readings, is the real one. (Readings
        // before a drop belong to an earlier window, ended early.)
        var inWindow: [UsageSample] = []
        for sample in samples.filter({ now.timeIntervalSince($0.at) < length && ($0.resetsAt ?? .distantPast) > now })
            .sorted(by: { $0.at < $1.at }) {
            if let last = inWindow.last, sample.percent < last.percent - 5 { inWindow = [] }
            inWindow.append(sample)
        }
        if let current, let last = inWindow.last, current.percent < last.percent - 5 { inWindow = [] }
        let ends = inWindow.compactMap(\.resetsAt) + [current?.resetsAt].compactMap { $0 }.filter { $0 > now }
        // Nothing used and a reset a whole window from the reading: no session running, only the five hours
        // one would get if it started then.
        let idle = percent == 0 && inWindow.allSatisfy { $0.percent == 0 }
            && current?.resetsAt.map { reset in
                abs(reset.timeIntervalSince(readAt ?? now) - length) < 180 || reset.timeIntervalSince(now) > length - 180
            } == true
        let resetsAt = idle ? nil : ends.min()
        // The current window; when its reset isn't known (it ended, nothing read since), the next stretch.
        let windowEnd = resetsAt ?? now.addingTimeInterval(length)
        let windowStart = windowEnd.addingTimeInterval(-length)
        let cell = length / Double(count)
        let sorted = samples.filter { $0.at >= windowStart && $0.at <= now }.sorted { $0.at < $1.at }

        // Events in this window: a drop before the reset was due (a free reset used, or one handed out), and
        // running out.
        var markers: [Marker] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            if b.percent < a.percent - 5 { markers.append(Marker(at: b.at, kind: .earlyReset)) }
            if a.percent < 100, b.percent >= 100 { markers.append(Marker(at: b.at, kind: .ranOut)) }
        }

        // The pace: what's been used over the whole window so far, idle hours and nights included. (A busy
        // stretch alone, run around the clock, would forecast running out far too soon.)
        var perHour = 0.0
        if resetsAt != nil {
            let hours = now.timeIntervalSince(windowStart) / 3600
            if hours > 0.25 { perHour = percent / hours }
        }
        let runsOutAt: Date? = {
            guard let resetsAt, percent < 100 else { return percent >= 100 ? now : nil }
            guard perHour > 0 else { return nil }
            let at = now.addingTimeInterval((100 - percent) / perHour * 3600)
            return at < resetsAt ? at : nil
        }()

        var cells: [Cell] = []
        for i in 0..<count {
            let start = windowStart.addingTimeInterval(Double(i) * cell), end = start.addingTimeInterval(cell)
            if resetsAt == nil {
                cells.append(current == nil && sorted.isEmpty ? .noData : .newWindow)
            } else if start <= now {
                // Used so far, by the end of this stretch (or now): the latest reading, the window starting at 0.
                let level = end > now ? percent : (sorted.last { $0.at < end }?.percent ?? 0)
                cells.append(.used(min(1, level / 100)))
            } else if let runsOutAt, runsOutAt < end {
                cells.append(runsOutAt >= start ? .runsOut : .locked)
            } else {
                let projected = percent + perHour * start.addingTimeInterval(cell / 2).timeIntervalSince(now) / 3600
                cells.append(.projected(min(1, projected / 100)))
            }
        }

        var lines: [Line] = []
        let resetLine = resetsAt.map { Line(text: "RESETS \(Self.when($0, now: now))", style: .dim) }
            ?? Line(text: "NEXT RESET UNKNOWN", style: .dim)
        let stale = readAt.map { now.timeIntervalSince($0) > 3600 } ?? false
        if current == nil && sorted.isEmpty {
            lines = [Line(text: "NO READINGS", style: .main), Line(text: "NOT CHECKED YET", style: .dim)]
        } else if resetsAt == nil {
            lines = [Line(text: "\(Int((100 - percent).rounded()))% LEFT", style: .main),
                     Line(text: "NO SESSION RUNNING", style: .dim), Line(text: "STARTS WITH NEXT USE", style: .dim)]
        } else {
            if let runsOutAt, runsOutAt <= now {
                lines.append(Line(text: "OUT UNTIL RESET", style: .warning))
            } else {
                lines.append(Line(text: "\(Int((100 - percent).rounded()))% LEFT", style: .main))
            }
            if let runsOutAt, runsOutAt > now {
                lines.append(Line(text: "RUNS OUT \(Self.when(runsOutAt, now: now))", style: .warning))
                lines.append(resetLine)
            } else if let resetsAt, perHour > 0.01 {
                let usedAtReset = min(100, percent + perHour * resetsAt.timeIntervalSince(now) / 3600)
                lines.append(Line(text: "~\(Int((100 - usedAtReset).rounded()))% AT RESET", style: .dim))
                lines.append(resetLine)
            } else {
                // No use yet in this window: nothing to project.
                lines.append(resetLine)
                if stale, let readAt { lines.append(Line(text: "READ \(Self.when(readAt, now: now))", style: .dim)) }
            }
        }
        // One marker per event: repeats of the same kind within 30 minutes (back-to-back readings) merge.
        var merged: [Marker] = []
        for marker in markers.sorted(by: { $0.at < $1.at }) {
            if merged.contains(where: { $0.kind == marker.kind && abs($0.at.timeIntervalSince(marker.at)) < 1800 }) { continue }
            merged.append(marker)
        }
        markers = merged
        return UsageTimeline(cells: cells, markers: markers, lines: lines, warning: runsOutAt != nil,
                             start: windowStart, end: windowEnd, notStarted: resetsAt == nil && !(current == nil && sorted.isEmpty))
    }

    /// "12:37", "Fri 03:24" or "Oct 24": as close as it needs to be.
    static func when(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        // In the Mac's own clock (12- or 24-hour): "5:29 PM" or "17:29".
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated)) + " " + date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
