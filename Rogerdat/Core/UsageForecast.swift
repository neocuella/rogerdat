import Foundation

/// One subscription's row on the Usage timeline: the last and next seven days in 6-hour pills, what happened
/// (use, resets, early resets) and what's ahead (projected use, running out, the next reset).
nonisolated struct UsageTimeline: Sendable {
    enum Cell: Equatable, Sendable {
        /// Use that happened (0...1 of the limit), or projected use ahead of now.
        case used(Double), projected(Double)
        /// The limit is reached in this stretch; after it, locked until the reset.
        case runsOut, locked
        /// A new window after the reset: no forecast yet. Or no readings for this stretch.
        case newWindow, noData
    }
    enum MarkerKind: Sendable { case reset, earlyReset, ranOut }
    struct Marker: Sendable { var at: Date; var kind: MarkerKind }

    var cells: [Cell]
    var markers: [Marker]
    /// Always in what's left: "Runs out Fri 03:24", "~25% left at reset" or "100% left"; then "Resets Fri 11:22".
    var headline: String
    var detail: String
    var warning: Bool

    static let days = 7.0
    static let hoursPerCell = 6.0
    static var cellCount: Int { Int(days * 2 * 24 / hoursPerCell) }

    /// The timeline's span: seven days back to seven days ahead.
    static func span(now: Date = .now) -> ClosedRange<Date> {
        now.addingTimeInterval(-days * 86_400)...now.addingTimeInterval(days * 86_400)
    }

    /// Builds a row from the readings of one window (weekly, or 5-hour for plans without a weekly limit) and
    /// the current reading.
    /// `readAt`: when the current reading came in (said when it's old: Claude only reports with a turn).
    static func build(samples: [UsageSample], current: UsageWindow?, window: UsageSample.Window,
                      readAt: Date? = nil, now: Date = .now) -> UsageTimeline {
        let span = span(now: now)
        let cell = hoursPerCell * 3600
        let sorted = samples.sorted { $0.at < $1.at }
        let length: TimeInterval = window == .week ? 7 * 86_400 : 5 * 3600

        // Markers from the readings: each scheduled reset that passed, and drops before one was due
        // (a reset handed out early, or a free reset used).
        // (Codex's reported reset time drifts by seconds between readings: times within 30 minutes are one reset.)
        var markers: [Marker] = []
        var resets: [Date] = []
        for reset in sorted.compactMap(\.resetsAt).sorted() where resets.last.map({ reset.timeIntervalSince($0) > 1800 }) ?? true {
            resets.append(reset)
        }
        for at in resets where at < now && span.contains(at) { markers.append(Marker(at: at, kind: .reset)) }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            if let due = a.resetsAt, b.at < due.addingTimeInterval(-600), b.percent < a.percent - 5 {
                markers.append(Marker(at: b.at, kind: .earlyReset))
            }
            if a.percent < 100, b.percent >= 100 { markers.append(Marker(at: b.at, kind: .ranOut)) }
        }

        // The pace in the current window: from its readings if they span an hour, else the average since it began.
        let percent = current?.current ?? sorted.last?.percent ?? 0
        let resetsAt = current?.resetsAt.flatMap { $0 > now ? $0 : nil }
        var perHour = 0.0
        if let resetsAt {
            let inWindow = sorted.filter { $0.resetsAt.map { abs($0.timeIntervalSince(resetsAt)) < 120 } ?? false }
            if let first = inWindow.first, let last = inWindow.last, last.at.timeIntervalSince(first.at) >= 3600 {
                perHour = max(0, (last.percent - first.percent) / (last.at.timeIntervalSince(first.at) / 3600))
            } else {
                let started = resetsAt.addingTimeInterval(-length)
                let hours = now.timeIntervalSince(started) / 3600
                if hours > 0.5 { perHour = percent / hours }
            }
        }
        let runsOutAt: Date? = {
            guard let resetsAt, percent < 100 else { return percent >= 100 ? now : nil }
            guard perHour > 0 else { return nil }
            let at = now.addingTimeInterval((100 - percent) / perHour * 3600)
            return at < resetsAt ? at : nil
        }()

        var cells: [Cell] = []
        for i in 0..<cellCount {
            let start = span.lowerBound.addingTimeInterval(Double(i) * cell), end = start.addingTimeInterval(cell)
            if end <= now {
                // What happened: the highest reading in this stretch.
                let inCell = sorted.filter { $0.at >= start && $0.at < end }
                if let peak = inCell.map(\.percent).max() { cells.append(.used(min(1, peak / 100))) }
                else { cells.append(.noData) }
            } else if let resetsAt, start < resetsAt {
                let mid = max(start, now).addingTimeInterval(min(cell, resetsAt.timeIntervalSince(max(start, now))) / 2)
                if let runsOutAt, runsOutAt < end {
                    cells.append(runsOutAt >= start ? .runsOut : .locked)
                } else {
                    let projected = percent + perHour * mid.timeIntervalSince(now) / 3600
                    cells.append(.projected(min(1, projected / 100)))
                }
            } else {
                cells.append(resetsAt == nil && current == nil ? .noData : .newWindow)
            }
        }
        if let resetsAt, span.contains(resetsAt), !markers.contains(where: { abs($0.at.timeIntervalSince(resetsAt)) < 1800 }) {
            markers.append(Marker(at: resetsAt, kind: .reset))
        }

        var headline: String, detail: String
        if current == nil && sorted.isEmpty {
            headline = "No readings yet"
            detail = "Shows after its next turn"
        } else if let runsOutAt {
            headline = runsOutAt <= now ? "Out until reset" : "Runs out \(Self.when(runsOutAt, now: now))"
            detail = resetsAt.map { "Resets \(Self.when($0, now: now))" } ?? ""
        } else if let resetsAt, perHour > 0.01 {
            let usedAtReset = min(100, percent + perHour * resetsAt.timeIntervalSince(now) / 3600)
            headline = "~\(Int((100 - usedAtReset).rounded()))% left at reset"
            detail = "\(Int((100 - percent).rounded()))% left · resets \(Self.when(resetsAt, now: now))"
        } else if let resetsAt {
            // No use yet in this window: nothing to project, so what's left.
            headline = "\(Int((100 - percent).rounded()))% left"
            detail = "Resets \(Self.when(resetsAt, now: now))"
        } else {
            headline = "\(Int((100 - percent).rounded()))% left"
            detail = "Reset time unknown"
        }
        if let readAt, now.timeIntervalSince(readAt) > 3600, !detail.isEmpty {
            detail += " · read \(Self.when(readAt, now: now))"
        }
        // One marker per event: repeats of the same kind within 30 minutes (back-to-back readings) merge.
        var merged: [Marker] = []
        for marker in markers.sorted(by: { $0.at < $1.at }) {
            if merged.contains(where: { $0.kind == marker.kind && abs($0.at.timeIntervalSince(marker.at)) < 1800 }) { continue }
            merged.append(marker)
        }
        markers = merged
        return UsageTimeline(cells: cells, markers: markers, headline: headline, detail: detail,
                             warning: runsOutAt != nil)
    }

    /// "12:37", "Fri 03:24" or "Oct 24": as close as it needs to be.
    static func when(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()) }
        if date.timeIntervalSince(now) < 6 * 86_400 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute())
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
