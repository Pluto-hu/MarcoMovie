// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Counts elapsed viewing time, never progress or the change in resume position.
/// The monotonic clock must agree with the media clock at the selected speed.
public struct ViewingClock: Sendable {
    private var anchor: (position: Int64, time: Double, speed: Double)?
    public init() {}

    public mutating func interrupt() { anchor = nil }

    public mutating func sample(position: Int64, time: Double, speed: Double, playing: Bool) -> Int {
        guard playing, time.isFinite, time >= 0, (0.1...8).contains(speed),
              (0...864_000_000).contains(position) else {
            interrupt()
            return 0
        }
        let prior = anchor
        guard let prior, speed == prior.speed, time > prior.time, position >= prior.position,
              time - prior.time <= 3 else {
            anchor = (position, time, speed)
            return 0
        }
        let elapsed = (time - prior.time) * 1000
        // Coalesce high frequency samples, including duplicate mini/fullscreen callbacks.
        if elapsed < 500 { return 0 }
        anchor = (position, time, speed)
        let advanced = Double(position - prior.position) / speed
        guard advanced > 0, abs(advanced - elapsed) <= max(200, elapsed * 0.35) else { return 0 }
        return Int(elapsed.rounded())
    }
}

public struct ViewingCredits: Codable, Sendable, Equatable {
    public let workID: String
    public let genres: [String]
    public let actors: [String]
    public let directors: [String]

    public init(workID: String, genres: [String], actors: [String], directors: [String]) {
        self.workID = workID
        self.genres = Self.clean(genres, limit: 6)
        self.actors = Self.clean(actors, limit: 16)
        self.directors = Self.clean(directors, limit: 6)
    }

    private static func clean(_ values: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values.prefix(48) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 36,
                  !["未知", "暂无", "暂无数据", "内详", "佚名", "其他", "null", "unknown", "n/a"].contains(value.lowercased()),
                  value.rangeOfCharacter(from: CharacterSet(charactersIn: ":/\\?@=&<>#").union(.controlCharacters)) == nil,
                  seen.insert(value.lowercased()).inserted else { continue }
            result.append(value)
            if result.count == limit { break }
        }
        return result
    }
}

public struct ViewingYear: Sendable {
    public struct Rank: Sendable, Equatable {
        public let name: String
        public let milliseconds: Int
        public let works: Int

        public init(name: String, milliseconds: Int, works: Int) {
            self.name = name
            self.milliseconds = milliseconds
            self.works = works
        }
    }
    public let year: Int
    public let monthly: [Int]
    public let workCount: Int
    public let activeDays: Int
    public let genres: [Rank]
    public let actors: [Rank]
    public let directors: [Rank]
    public var total: Int { monthly.reduce(0, +) }
}

/// Local only. Keys are opaque identifiers, never titles, playback URLs or credentials.
public struct ViewingJournal: Codable, Sendable {
    private struct Record: Codable, Sendable {
        var credits: ViewingCredits
        var days: [Int: Int] = [:] // Local Gregorian YYYYMMDD -> wall milliseconds.
    }

    private var records: [String: Record] = [:]
    public init() {}
    public var isEmpty: Bool { records.isEmpty }

    public mutating func append(key: String, credits: ViewingCredits, milliseconds: Int, ending: Date,
                                timeZone: TimeZone = .current) {
        guard !key.isEmpty, !credits.workID.isEmpty, (1...60_000).contains(milliseconds),
              ending.timeIntervalSince1970.isFinite else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var remaining = milliseconds
        var end = ending
        while remaining > 0 {
            let moment = end.addingTimeInterval(-0.0005)
            let parts = calendar.dateComponents([.year, .month, .day], from: moment)
            guard let y = parts.year, (2000...2200).contains(y), let m = parts.month, let d = parts.day else { return }
            let id = y * 10_000 + m * 100 + d
            let elapsed = end.timeIntervalSince(calendar.startOfDay(for: moment)) * 1000
            let chunk = min(remaining, max(1, Int(elapsed.rounded())))
            if records[key]?.credits.workID != credits.workID { records[key] = Record(credits: credits) }
            if let old = records[key]?.credits, old != credits {
                records[key]?.credits = ViewingCredits(workID: credits.workID,
                    genres: credits.genres.isEmpty ? old.genres : credits.genres,
                    actors: credits.actors.isEmpty ? old.actors : credits.actors,
                    directors: credits.directors.isEmpty ? old.directors : credits.directors)
            }
            let previous = min(90_000_000, max(0, records[key]?.days[id] ?? 0))
            records[key]?.days[id] = min(90_000_000, previous + chunk)
            remaining -= chunk
            end = end.addingTimeInterval(-Double(chunk) / 1000)
        }
    }

    @discardableResult
    public mutating func retain(_ allowed: Set<String>) -> Bool {
        let previous = records.count
        records = records.filter { allowed.contains($0.key) }
        return records.count != previous
    }

    public var years: [Int] {
        Set(records.values.flatMap { $0.days.keys.map { $0 / 10_000 } }).filter { (2000...2200).contains($0) }.sorted(by: >)
    }

    public func dailyDuration(forDayID dayID: Int) -> Int {
        var sum = 0
        for record in records.values {
            if let ms = record.days[dayID], (1...90_000_000).contains(ms) {
                sum += ms
            }
        }
        return sum
    }

    public func dailyDurations(from startDayID: Int, through endDayID: Int) -> [Int: Int] {
        guard startDayID <= endDayID else { return [:] }
        var map: [Int: Int] = [:]
        for record in records.values {
            for (dayID, ms) in record.days where dayID >= startDayID && dayID <= endDayID && (1...90_000_000).contains(ms) {
                map[dayID, default: 0] += ms
            }
        }
        return map
    }

    public func report(year: Int) -> ViewingYear {
        var monthly = [Int](repeating: 0, count: 12)
        var days = Set<Int>()
        var works = Set<String>()
        var summaries: [(ViewingCredits, Int)] = []
        for record in records.values {
            var amount = 0
            for (date, duration) in record.days where date / 10_000 == year {
                let month = date / 100 % 100
                guard (1...12).contains(month), (1...31).contains(date % 100), (1...90_000_000).contains(duration) else { continue }
                monthly[month - 1] += duration
                amount += duration
                days.insert(date)
            }
            if amount > 0 {
                works.insert(record.credits.workID)
                summaries.append((record.credits, amount))
            }
        }
        func rank(_ field: KeyPath<ViewingCredits, [String]>) -> [ViewingYear.Rank] {
            var groups: [String: (time: Int, ids: Set<String>)] = [:]
            for (credit, duration) in summaries {
                for value in credit[keyPath: field] {
                    groups[value, default: (0, [])].time += duration
                    groups[value]?.ids.insert(credit.workID)
                }
            }
            return groups.map { ViewingYear.Rank(name: $0.key, milliseconds: $0.value.time, works: $0.value.ids.count) }
                .sorted {
                    if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                    if $0.works != $1.works { return $0.works > $1.works }
                    return $0.name < $1.name
                }
        }
        return ViewingYear(year: year, monthly: monthly, workCount: works.count, activeDays: days.count,
                           genres: rank(\.genres), actors: rank(\.actors), directors: rank(\.directors))
    }

    public func availablePeriods(
        for granularity: ViewingReportGranularity,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current,
        limit: Int = 24
    ) -> [ViewingPeriodKey] {
        let currentKey = ViewingPeriodKey.current(for: granularity, referenceDate: referenceDate, timeZone: timeZone)
        var set: Set<ViewingPeriodKey> = [currentKey]

        for record in records.values {
            for (dayID, duration) in record.days where (1...90_000_000).contains(duration) {
                guard let key = ViewingPeriodKey.containing(dayID: dayID, granularity: granularity, timeZone: timeZone) else {
                    continue
                }
                set.insert(key)
            }
        }
        return Array(set.sorted(by: { $0.sortOrderKey > $1.sortOrderKey }).prefix(max(1, limit)))
    }

    public func report(for key: ViewingPeriodKey, timeZone: TimeZone = .current) -> ViewingPeriodReport {
        let calendar = Self.isoMondayCalendar(timeZone: timeZone)
        let spec = key.bucketSpecification(calendar: calendar)
        var buckets = [Int](repeating: 0, count: spec.labels.count)
        var activeDaySet = Set<Int>()
        var workSet = Set<String>()
        var summaries: [(ViewingCredits, Int)] = []

        for record in records.values {
            var workDuration = 0
            for (dayID, duration) in record.days {
                guard (1...90_000_000).contains(duration),
                      dayID >= spec.startDayID,
                      dayID <= spec.endDayID,
                      let bucketIdx = spec.bucketIndex(dayID),
                      buckets.indices.contains(bucketIdx)
                else { continue }
                buckets[bucketIdx] += duration
                workDuration += duration
                activeDaySet.insert(dayID)
            }
            if workDuration > 0 {
                workSet.insert(record.credits.workID)
                summaries.append((record.credits, workDuration))
            }
        }

        func rank(_ field: KeyPath<ViewingCredits, [String]>) -> [ViewingYear.Rank] {
            var groups: [String: (time: Int, ids: Set<String>)] = [:]
            for (credit, duration) in summaries {
                for value in credit[keyPath: field] {
                    groups[value, default: (0, [])].time += duration
                    groups[value]?.ids.insert(credit.workID)
                }
            }
            return groups.map { ViewingYear.Rank(name: $0.key, milliseconds: $0.value.time, works: $0.value.ids.count) }
                .sorted {
                    if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
                    if $0.works != $1.works { return $0.works > $1.works }
                    return $0.name < $1.name
                }
        }

        return ViewingPeriodReport(
            key: key,
            granularity: key.granularity,
            periodLabel: spec.periodLabel,
            menuTitle: spec.menuTitle,
            bucketUnitHint: spec.unitHint,
            bucketLabels: spec.labels,
            buckets: buckets,
            workCount: workSet.count,
            activeDays: activeDaySet.count,
            genres: rank(\.genres),
            actors: rank(\.actors),
            directors: rank(\.directors)
        )
    }

    fileprivate static func isoMondayCalendar(timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.firstWeekday = 2 // Monday
        cal.minimumDaysInFirstWeek = 4
        return cal
    }

    fileprivate static func date(fromDayID dayID: Int, calendar: Calendar) -> Date? {
        let y = dayID / 10_000
        let m = (dayID / 100) % 100
        let d = dayID % 100
        guard (1999...2201).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 12
        guard let dt = calendar.date(from: comps) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: dt)
        guard check.year == y, check.month == m, check.day == d else { return nil }
        return dt
    }

    fileprivate static func dayID(from date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let y = min(max(parts.year ?? 2026, 1999), 2201)
        let m = min(max(parts.month ?? 1, 1), 12)
        let d = min(max(parts.day ?? 1, 1), 31)
        return y * 10_000 + m * 100 + d
    }
}

public enum ViewingReportGranularity: Int, CaseIterable, Sendable {
    case week = 0
    case month = 1
    case quarter = 2
    case year = 3

    public var shortTitle: String {
        switch self {
        case .week: return "周报"
        case .month: return "月报"
        case .quarter: return "季报"
        case .year: return "年报"
        }
    }

    public var tapChartHint: String {
        switch self {
        case .week: return "轻点柱形查看单日观影时长"
        case .month: return "滑动或轻点日期查看当日观影时长"
        case .quarter: return "轻点月份查看季度内各月时长"
        case .year: return "轻点月份查看全年各月时长"
        }
    }
}

public enum ViewingPeriodKey: Hashable, Sendable {
    /// Monday `YYYYMMDD` of the 7-day week.
    case week(mondayDayID: Int)
    case month(year: Int, month: Int)
    case quarter(year: Int, quarter: Int)
    case year(Int)

    public var granularity: ViewingReportGranularity {
        switch self {
        case .week: return .week
        case .month: return .month
        case .quarter: return .quarter
        case .year: return .year
        }
    }

    public var sortOrderKey: Int {
        switch self {
        case .week(let monday): return monday
        case .month(let y, let m): return y * 100 + m
        case .quarter(let y, let q): return y * 10 + q
        case .year(let y): return y
        }
    }

    public static func current(
        for granularity: ViewingReportGranularity,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> ViewingPeriodKey {
        let cal = ViewingJournal.isoMondayCalendar(timeZone: timeZone)
        let dayID = ViewingJournal.dayID(from: referenceDate, calendar: cal)
        return containing(dayID: dayID, granularity: granularity, timeZone: timeZone)
            ?? .year(cal.component(.year, from: referenceDate))
    }

    public static func containing(
        dayID: Int,
        granularity: ViewingReportGranularity,
        timeZone: TimeZone = .current
    ) -> ViewingPeriodKey? {
        let cal = ViewingJournal.isoMondayCalendar(timeZone: timeZone)
        guard let date = ViewingJournal.date(fromDayID: dayID, calendar: cal) else { return nil }
        let y = dayID / 10_000
        let m = (dayID / 100) % 100
        switch granularity {
        case .week:
            let weekday = cal.component(.weekday, from: date)
            // Gregorian weekday: Sunday = 1, Monday = 2 ... Saturday = 7 -> offset to Monday:
            let deltaToMonday = (weekday == 1) ? -6 : (2 - weekday)
            guard let monday = cal.date(byAdding: .day, value: deltaToMonday, to: date) else {
                return nil
            }
            return .week(mondayDayID: ViewingJournal.dayID(from: monday, calendar: cal))
        case .month:
            return .month(year: y, month: m)
        case .quarter:
            return .quarter(year: y, quarter: ((m - 1) / 3) + 1)
        case .year:
            return .year(y)
        }
    }

    fileprivate struct BucketSpec {
        let startDayID: Int
        let endDayID: Int
        let periodLabel: String
        let menuTitle: String
        let unitHint: String
        let labels: [String]
        let summaryLabels: [String]
        let bucketIndex: (Int) -> Int?
    }

    fileprivate func bucketSpecification(calendar: Calendar) -> BucketSpec {
        switch self {
        case .week(let mondayID):
            let start = ViewingJournal.date(fromDayID: mondayID, calendar: calendar) ?? Date()
            var dayIDs: [Int] = []
            for offset in 0..<7 {
                let dt = calendar.date(byAdding: .day, value: offset, to: start) ?? start
                dayIDs.append(ViewingJournal.dayID(from: dt, calendar: calendar))
            }
            let endID = dayIDs.last ?? mondayID
            let sy = mondayID / 10_000
            let sm = (mondayID / 100) % 100
            let sd = mondayID % 100
            let ey = endID / 10_000
            let em = (endID / 100) % 100
            let ed = endID % 100
            let weekdayNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            let shortNames = ["一", "二", "三", "四", "五", "六", "日"]
            let indexMap = Dictionary(
                dayIDs.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            let summaryLabels = dayIDs.enumerated().map { idx, id in
                "\(weekdayNames[idx])（\((id / 100) % 100)/\(id % 100)）"
            }
            let periodTitle = sy == ey
                ? "\(sy) 年 \(sm) 月 \(sd) 日 – \(em) 月 \(ed) 日"
                : "\(sy) 年 \(sm) 月 \(sd) 日 – \(ey) 年 \(em) 月 \(ed) 日"
            let menuLabel = sy == ey
                ? String(format: "%04d · %02d/%02d – %02d/%02d", sy, sm, sd, em, ed)
                : String(format: "%04d/%02d/%02d – %04d/%02d/%02d", sy, sm, sd, ey, em, ed)
            return BucketSpec(
                startDayID: mondayID,
                endDayID: endID,
                periodLabel: periodTitle,
                menuTitle: menuLabel,
                unitHint: "周观影时光",
                labels: shortNames,
                summaryLabels: summaryLabels,
                bucketIndex: { indexMap[$0] }
            )

        case .month(let year, let month):
            let safeM = min(max(month, 1), 12)
            let firstID = year * 10_000 + safeM * 100 + 1
            let daysCount: Int = {
                if let dt = ViewingJournal.date(fromDayID: firstID, calendar: calendar),
                   let range = calendar.range(of: .day, in: .month, for: dt)
                {
                    return range.count
                }
                return 30
            }()
            let endID = year * 10_000 + safeM * 100 + daysCount
            let labels = (1...daysCount).map { "\($0)" }
            let summaryLabels = (1...daysCount).map { "\(safeM) 月 \($0) 日" }
            return BucketSpec(
                startDayID: firstID,
                endDayID: endID,
                periodLabel: "\(year) 年 \(safeM) 月",
                menuTitle: "\(year) 年 \(safeM) 月",
                unitHint: "月度观影时光",
                labels: labels,
                summaryLabels: summaryLabels,
                bucketIndex: { dayID in
                    guard dayID / 100 == year * 100 + safeM else { return nil }
                    let d = dayID % 100
                    return (1...daysCount).contains(d) ? (d - 1) : nil
                }
            )

        case .quarter(let year, let quarter):
            let safeQ = min(max(quarter, 1), 4)
            let startMonth = (safeQ - 1) * 3 + 1
            let endMonth = startMonth + 2
            let startID = year * 10_000 + startMonth * 100 + 1
            let endID = year * 10_000 + endMonth * 100 + 31
            let months = [startMonth, startMonth + 1, endMonth]
            let labels = months.map { "\($0)月" }
            let summaryLabels = months.map { "\(year) 年 \($0) 月" }
            return BucketSpec(
                startDayID: startID,
                endDayID: endID,
                periodLabel: "\(year) 年 第 \(safeQ) 季度（\(startMonth)–\(endMonth) 月）",
                menuTitle: "\(year) Q\(safeQ)",
                unitHint: "季度观影时光",
                labels: labels,
                summaryLabels: summaryLabels,
                bucketIndex: { dayID in
                    guard dayID / 10_000 == year else { return nil }
                    let m = (dayID / 100) % 100
                    guard (startMonth...endMonth).contains(m) else { return nil }
                    return m - startMonth
                }
            )

        case .year(let year):
            let startID = year * 10_000 + 101
            let endID = year * 10_000 + 1231
            let labels = (1...12).map { "\($0)" }
            let summaryLabels = (1...12).map { "\($0) 月" }
            return BucketSpec(
                startDayID: startID,
                endDayID: endID,
                periodLabel: "\(year) 年",
                menuTitle: "\(year) 年",
                unitHint: "年度观影时光",
                labels: labels,
                summaryLabels: summaryLabels,
                bucketIndex: { dayID in
                    guard dayID / 10_000 == year else { return nil }
                    let m = (dayID / 100) % 100
                    return (1...12).contains(m) ? (m - 1) : nil
                }
            )
        }
    }

    public func periodLabel(timeZone: TimeZone = .current) -> String {
        bucketSpecification(calendar: ViewingJournal.isoMondayCalendar(timeZone: timeZone)).periodLabel
    }

    public func menuTitle(timeZone: TimeZone = .current) -> String {
        bucketSpecification(calendar: ViewingJournal.isoMondayCalendar(timeZone: timeZone)).menuTitle
    }

    public func bucketSummaryLabel(at index: Int, timeZone: TimeZone = .current) -> String {
        let spec = bucketSpecification(calendar: ViewingJournal.isoMondayCalendar(timeZone: timeZone))
        guard spec.summaryLabels.indices.contains(index) else { return "" }
        return spec.summaryLabels[index]
    }
}

public struct ViewingPeriodReport: Sendable, Equatable {
    public let key: ViewingPeriodKey
    public let granularity: ViewingReportGranularity
    public let periodLabel: String
    public let menuTitle: String
    public let bucketUnitHint: String
    public let bucketLabels: [String]
    public let buckets: [Int]
    public let workCount: Int
    public let activeDays: Int
    public let genres: [ViewingYear.Rank]
    public let actors: [ViewingYear.Rank]
    public let directors: [ViewingYear.Rank]

    public var total: Int { buckets.reduce(0, +) }
}
