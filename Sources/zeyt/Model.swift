import Foundation

/// Rules of the UI concept ("Zeiterfassung – Menüleisten-App"), free of UI code so they can be tested.
enum Rules {
    static let labelMax = 32
    /// Labels longer than this are shortened in the middle when not being edited.
    static let labelShow = 24
    static let paletteSize = 6

    /// Normalizes typed text to a label name (without "#"): lowercase letters, digits, umlauts;
    /// whitespace and "_" become "-", other characters are dropped.
    static func tag(_ raw: String) -> String {
        var v = raw.lowercased()
        while v.hasPrefix("#") { v.removeFirst() }
        v = v.replacingOccurrences(of: "[\\s_]+", with: "-", options: .regularExpression)
        v = v.replacingOccurrences(of: "[^\\p{L}\\p{N}-]", with: "", options: .regularExpression)
        v = v.replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
        v = v.replacingOccurrences(of: "^-+", with: "", options: .regularExpression)
        return String(v.prefix(labelMax))
    }

    /// Stops are stored as "pause"/"feierabend"; typed, the word in the app's language works too
    /// (e.g. "break"/"done"). Returns the stored word, or nil if `text` is no stop.
    static func stop(_ text: String) -> String? {
        let w = text.trimmingCharacters(in: .whitespaces).lowercased()
        if w == "pause" || w == L("pause").lowercased() { return "pause" }
        if w == "feierabend" || w == L("feierabend").lowercased() { return "feierabend" }
        return nil
    }

    /// Pause and end of day are the same thing, a stop; only its place tells them apart. The stored word follows
    /// it: "feierabend" for a day's last entry, "pause" for every other stop. `entries` sorted by date.
    static func namingStops(_ entries: [Entry]) -> [Entry] {
        let cal = Calendar.current
        return entries.enumerated().map { i, e in
            guard e.isStop else { return e }
            let last = i + 1 == entries.count || !cal.isDate(entries[i + 1].date, inSameDayAs: e.date)
            let word = last ? "feierabend" : "pause"
            return e.text == word ? e : Entry(id: e.id, date: e.date, text: word)
        }
    }

    /// Why an entry with the stored `text` can't start at `date`: its day's `others` (without the entry being
    /// edited) already have one at that minute, a stop has no task before it to end (nothing ran since the
    /// start of the day or the last stop: a second "feierabend"), or the same activity already runs.
    enum Placement: Equatable {
        case sameMinute(Date)
        case nothingRunning
        case alreadyRunning(Date)
    }

    static func placement(_ text: String, at date: Date, among others: [Entry]) -> Placement? {
        let cal = Calendar.current
        let day = others.filter { cal.isDate($0.date, inSameDayAs: date) }.sorted { $0.date < $1.date }
        if let same = day.first(where: { cal.isDate($0.date, equalTo: date, toGranularity: .minute) }) {
            return .sameMinute(same.date)
        }
        let before = day.last { $0.date < date }
        if stop(text) != nil {
            return before == nil || before!.isStop ? .nothingRunning : nil
        }
        if let before, before.text == text { return .alreadyRunning(before.date) }
        return nil
    }

    /// Splits pasted or typed "label comment" at the first whitespace.
    static func splitLabel(_ raw: String) -> (label: String, comment: String)? {
        var v = Substring(raw)
        while v.hasPrefix("#") { v = v.dropFirst() }
        guard let space = v.firstIndex(where: \.isWhitespace) else { return nil }
        let rest = v[v.index(after: space)...]
        return (tag(String(v[..<space])), String(rest.drop(while: \.isWhitespace)))
    }

    /// Shortens in the middle: "kundenportal…se-zwei".
    static func mid(_ text: String, _ n: Int) -> String {
        guard text.count > n else { return text }
        let a = Int((Double(n - 1) * 0.6).rounded(.up))
        let b = n - 1 - a
        return String(text.prefix(a)) + "…" + String(text.suffix(b))
    }

    static func isoWeek(_ date: Date) -> Int {
        Calendar(identifier: .iso8601).component(.weekOfYear, from: date)
    }

    /// Start of a line added below the entry at `after` (Shift+Enter): halfway to the next entry,
    /// on 5 minutes if there is room; after the last entry "now" (rounded) if that is later, else 30 min on.
    /// Stays on the same day.
    static func insertTime(after: Date, next: Date?, now: Date) -> Date {
        let cal = Calendar.current
        let minute: TimeInterval = 60
        if let next {
            let mid = after.addingTimeInterval(next.timeIntervalSince(after) / 2)
            let slot = Date(timeIntervalSinceReferenceDate: (mid.timeIntervalSinceReferenceDate / (5 * minute)).rounded(.down) * 5 * minute)
            if slot > after, slot < next { return slot }
            let exact = Date(timeIntervalSinceReferenceDate: (mid.timeIntervalSinceReferenceDate / minute).rounded(.down) * minute)
            return exact > after ? exact : after
        }
        let rounded = roundedNow(now, on: after)
        if cal.isDate(now, inSameDayAs: after), rounded > after { return rounded }
        let later = after.addingTimeInterval(30 * minute)
        let lastSlot = cal.date(bySettingHour: 23, minute: 55, second: 0, of: after)!
        return cal.isDate(later, inSameDayAs: after) ? min(later, lastSlot) : max(after, lastSlot)
    }

    /// The input time follows "now", rounded to 5 minutes.
    static func roundedNow(_ now: Date, on day: Date) -> Date {
        let cal = Calendar.current
        let c = cal.dateComponents([.hour, .minute], from: now)
        let m = min(Int((Double(c.hour! * 60 + c.minute!) / 5).rounded()) * 5, 1435)
        return cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day)!
    }

    /// A stop at `time` is "Feierabend" if nothing follows it, otherwise "Pause".
    static func stopIsEndOfDay(_ entries: [Entry], at time: Date) -> Bool {
        guard let last = entries.last else { return true }
        return time >= last.date
    }

    /// The activity to continue at `time`, if continuing makes sense there:
    /// not in the future, the last entry before is a stop, no entry at `time` yet,
    /// and the task before that stop has a label.
    static func resume(_ entries: [Entry], at time: Date, now: Date) -> Entry? {
        let cal = Calendar.current
        if cal.startOfDay(for: time) > cal.startOfDay(for: now) { return nil }
        if cal.isDate(time, inSameDayAs: now), time > now.addingTimeInterval(5 * 60) { return nil }
        if entries.contains(where: { $0.date == time }) { return nil }
        let before = entries.filter { $0.date < time }
        guard let stop = before.last, stop.isStop else { return nil }
        guard let task = before.dropLast().last(where: { !$0.isStop }), !task.label.isEmpty else { return nil }
        return task
    }

    // MARK: Labels

    struct LabelStat {
        let label: String
        var count = 0
        var last = Date.distantPast
        var comment = ""
    }

    /// Used labels in order of first use, then labels that only exist in the registry.
    static func labelStats(_ entries: [Entry], registry: [String: LabelInfo]) -> [LabelStat] {
        var order: [String] = []
        var stats: [String: LabelStat] = [:]
        for e in entries where !e.isStop && !e.label.isEmpty {
            if stats[e.label] == nil {
                order.append(e.label)
                stats[e.label] = LabelStat(label: e.label)
            }
            stats[e.label]!.count += 1
            if e.date >= stats[e.label]!.last {
                stats[e.label]!.last = e.date
                stats[e.label]!.comment = e.title
            }
        }
        for l in registry.keys.sorted() where stats[l] == nil {
            order.append(l)
            stats[l] = LabelStat(label: l)
        }
        return order.map { stats[$0]! }
    }

    static func meta(_ info: LabelInfo?, label: String = "") -> String {
        guard let info, !info.account.isEmpty, !info.project.isEmpty else {
            let kind = LabelKind.of(label)
            return kind.isAbsence ? kind.title : L("Account & Projekt fehlen")
        }
        return L("%1$@ › %2$@", info.account, info.project)
    }

    struct Suggestion: Identifiable, Equatable {
        let label: String
        let meta: String
        let isNew: Bool
        /// "pause"/"feierabend": goes into the line without "#".
        var stop = false
        var id: String { (stop ? "stop:" : "") + label }
    }

    /// The suggestions with the stops whose word starts with `query` (in the app's language or as stored),
    /// after the labels that start with it too. A "new label" item with a stop's word is dropped.
    static func withStops(_ items: [Suggestion], query: String) -> [Suggestion] {
        let q = query.lowercased()
        guard !q.isEmpty else { return items }
        let stops: [Suggestion] = [("pause", L("Pause, zählt nicht als Arbeitszeit")), ("feierabend", L("Ende des Arbeitstags"))]
            .compactMap { stored, meta in
                let word = L(stored).lowercased()
                guard word.hasPrefix(q) || stored.hasPrefix(q) else { return nil }
                return Suggestion(label: word.hasPrefix(q) ? word : stored, meta: meta, isNew: false, stop: true)
            }
        guard !stops.isEmpty else { return items }
        var rest = items.filter { !($0.isNew && Rules.stop($0.label) != nil) }
        let at = rest.prefix { !$0.isNew && $0.label.lowercased().hasPrefix(q) }.count
        rest.insert(contentsOf: stops, at: at)
        return rest
    }

    /// Label suggestions: all (most recently used first) or filtered by label, account and project.
    static func suggest(_ query: String, stats: [LabelStat], registry: [String: LabelInfo], limit: Int = 6) -> [Suggestion] {
        let q = query.lowercased()
        func haystack(_ s: LabelStat) -> String {
            let i = registry[s.label]
            return "\(s.label) \(i?.account ?? "") \(i?.project ?? "")".lowercased()
        }
        var list = q.isEmpty ? stats : stats.filter { haystack($0).contains(q) }
        list.sort { a, b in
            if !q.isEmpty {
                let ap = a.label.lowercased().hasPrefix(q), bp = b.label.lowercased().hasPrefix(q)
                if ap != bp { return ap }
            }
            if a.last != b.last { return a.last > b.last }
            return a.count > b.count
        }
        var items = list.prefix(limit).map { Suggestion(label: $0.label, meta: meta(registry[$0.label], label: $0.label), isNew: false) }
        if !q.isEmpty, !items.contains(where: { $0.label.lowercased() == q }) {
            items.append(Suggestion(label: query, meta: L("Neu · Account & Projekt noch zuordnen"), isNew: true))
        }
        return items
    }

    enum Field { case account, project }

    struct Option: Identifiable, Equatable {
        let value: String
        let account: String
        let meta: String
        let isNew: Bool
        var id: String { "\(value)|\(account)|\(isNew)" }
    }

    /// Options for the account/project comboboxes of the label editor, with the number of labels per value.
    /// Projects are limited to the current account if there is one.
    static func options(_ field: Field, query: String, account currentAccount: String, excluding label: String,
                        registry: [String: LabelInfo], limit: Int = 6) -> [Option] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var counts: [String: (value: String, account: String, n: Int)] = [:]
        for (l, info) in registry where l != label {
            let value = field == .account ? info.account : info.project
            guard !value.isEmpty else { continue }
            if field == .project, !currentAccount.isEmpty, info.account != currentAccount { continue }
            let key = field == .project ? "\(value)|\(info.account)" : value
            counts[key, default: (value, info.account, 0)].n += 1
        }
        var list = Array(counts.values)
        if !q.isEmpty {
            list = list.filter { "\($0.value) \(field == .project ? $0.account : "")".lowercased().contains(q) }
        }
        list.sort { a, b in
            if !q.isEmpty {
                let ap = a.value.lowercased().hasPrefix(q), bp = b.value.lowercased().hasPrefix(q)
                if ap != bp { return ap }
            }
            return a.n != b.n ? a.n > b.n : a.value < b.value
        }
        var items = list.prefix(limit).map { m in
            let count = m.n == 1 ? L("1 Label") : L("%@ Labels", String(m.n))
            let meta = field == .project && currentAccount.isEmpty ? L("%1$@ · %2$@", m.account, count) : count
            return Option(value: m.value, account: m.account, meta: meta, isNew: false)
        }
        if !q.isEmpty, !list.contains(where: { $0.value.lowercased() == q }) {
            let v = query.trimmingCharacters(in: .whitespaces)
            let meta = field == .account ? L("Neuer Account")
                : currentAccount.isEmpty ? L("Neues Projekt") : L("Neues Projekt für %@", currentAccount)
            items.append(Option(value: v, account: "", meta: meta, isNew: true))
        }
        return items
    }
}

/// A day as text ("08:00 #alpha Sync", one entry per line): copy/paste between days and other apps.
enum DayText {
    struct Item: Equatable {
        let hour: Int
        let minute: Int
        let text: String
    }

    static func make(_ entries: [Entry]) -> String {
        entries.map { "\(Fmt.time.string(from: $0.date)) \($0.text)" }.joined(separator: "\n")
    }

    /// Reads "HH:mm text" lines (also "9.30", tabs); everything else is skipped, e.g. zeyt headers.
    /// With several days (zeyt date lines), only the first one is taken. nil if there is no entry.
    /// `strict`: nil as soon as a line of the day is something else, so that any text
    /// that merely contains a time isn't taken for a day.
    static func parse(_ text: String, strict: Bool = false) -> [Item]? {
        var items: [Item] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
                if items.isEmpty { continue } else { break }
            }
            if strict, line.isEmpty || line.hasPrefix("'") { continue }
            guard let m = line.range(of: #"^\d{1,2}[:.]\d{2}(?=\s|$)"#, options: .regularExpression),
                  let t = Fmt.parseTime(String(line[m])) else {
                if strict { return nil }
                continue
            }
            let rest = line[m.upperBound...].trimmingCharacters(in: .whitespaces)
            items.append(Item(hour: t.hour, minute: t.minute, text: rest))
        }
        return items.isEmpty ? nil : items.sorted { ($0.hour, $0.minute) < ($1.hour, $1.minute) }
    }

    /// Days from `from` to `to`; weekends are skipped unless asked for.
    static func days(from: Date, to: Date, weekends: Bool) -> [Date] {
        let cal = Calendar.current
        var d = cal.startOfDay(for: from)
        let last = cal.startOfDay(for: to)
        var result: [Date] = []
        while d <= last {
            if weekends || !cal.isDateInWeekend(d) { result.append(d) }
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        return result
    }
}

/// Hours and absence of one day, for the week strip and the calendar.
struct DaySummary: Identifiable {
    let date: Date
    let worked: TimeInterval
    let absence: Absence?
    /// Only absence entries that day: the icon replaces the hours.
    let onlyAbsence: Bool
    /// Time per label that day ("" = unlabeled), counted or not.
    var labels: [String: TimeInterval] = [:]
    var id: Date { date }

    static func make(_ date: Date, entries: [Entry], now: Date, uncounted: Set<String> = []) -> DaySummary {
        let tasks = entries.filter { !$0.isStop }
        let absence = tasks.lazy.compactMap(\.absence).first
        let blocks = Block.compute(entries, now: now)
        var labels: [String: TimeInterval] = [:]
        for b in blocks where b.kind == .task && b.duration > 0 { labels[b.entry.label, default: 0] += b.duration }
        return DaySummary(date: date, worked: Block.worked(blocks, uncounted: uncounted),
                          absence: absence, onlyAbsence: absence != nil && tasks.allSatisfy { $0.absence != nil },
                          labels: labels)
    }

    /// Time on any of these labels that day.
    func time(on labels: Set<String>) -> TimeInterval {
        labels.reduce(0) { $0 + (self.labels[$1] ?? 0) }
    }

    /// A day with work on it (not only absence).
    var isWorkday: Bool { worked > 0 && !onlyAbsence }
}

/// Figures for a run of days (week or month in the calendar).
struct PeriodStats: Equatable {
    /// Hours and BT: tasks whose label counts.
    var worked: TimeInterval = 0
    /// Days with work (not only absence).
    var workdays = 0
    /// Breaks on workdays.
    var paused: TimeInterval = 0
    /// Average start (first task) and end of the workdays, as seconds after midnight.
    var start: TimeInterval?
    var end: TimeInterval?
    /// Worked time per label ("" = unlabeled), most first; adds up to `worked`.
    var labels: [LabelTime] = []
    /// Days with an absence, per kind.
    var absences: [Absence: Int] = [:]

    struct LabelTime: Equatable {
        let label: String
        let seconds: TimeInterval
    }

    var perWorkday: TimeInterval { workdays > 0 ? worked / Double(workdays) : 0 }

    static func make(days: [Date], entries byDay: [Date: [Entry]], now: Date, uncounted: Set<String> = []) -> PeriodStats {
        let cal = Calendar.current
        var s = PeriodStats()
        var perLabel: [String: TimeInterval] = [:]
        var starts: [TimeInterval] = [], ends: [TimeInterval] = []
        for day in days {
            let entries = byDay[cal.startOfDay(for: day)] ?? []
            let blocks = Block.compute(entries, now: now)
            let summary = DaySummary.make(day, entries: entries, now: now, uncounted: uncounted)
            s.worked += summary.worked
            if let a = summary.absence { s.absences[a, default: 0] += 1 }
            for b in blocks where b.kind == .task && !uncounted.contains(Rules.tag(b.entry.label)) && b.duration > 0 {
                perLabel[b.entry.label, default: 0] += b.duration
            }
            guard summary.isWorkday else { continue }
            s.workdays += 1
            s.paused += Block.paused(blocks)
            let midnight = cal.startOfDay(for: day)
            if let first = blocks.first(where: { $0.kind == .task && $0.entry.absence == nil }) {
                starts.append(first.entry.date.timeIntervalSince(midnight))
            }
            if let last = blocks.last {
                let end: Date? = last.kind == .end ? last.entry.date : last.running ? now : last.end
                if let end { ends.append(end.timeIntervalSince(midnight)) }
            }
        }
        s.start = starts.isEmpty ? nil : starts.reduce(0, +) / Double(starts.count)
        s.end = ends.isEmpty ? nil : ends.reduce(0, +) / Double(ends.count)
        s.labels = perLabel.map { LabelTime(label: $0.key, seconds: $0.value) }
            .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.label < $1.label }
        return s
    }
}

/// When time went into some labels: all of it, per month, first and last day.
struct LabelHistory: Equatable {
    var total: TimeInterval = 0
    /// Days with time on the labels.
    var days = 0
    var first: Date?
    var last: Date?
    /// Months with time on the labels, newest first.
    var months: [Month] = []

    struct Month: Equatable {
        /// First day of the month.
        let month: Date
        let seconds: TimeInterval
        let days: Int
    }

    /// Like the calendar's days: time on the labels whether they count or not.
    static func make(entries: [Entry], labels: Set<String>, now: Date) -> LabelHistory {
        let cal = Calendar.current
        var h = LabelHistory()
        var perMonth: [Date: (seconds: TimeInterval, days: Int)] = [:]
        // Only days that have one of the labels need their blocks.
        let byDay = Dictionary(grouping: entries) { cal.startOfDay(for: $0.date) }
        for (day, list) in byDay where list.contains(where: { labels.contains($0.label) }) {
            let seconds = DaySummary.make(day, entries: list.sorted { $0.date < $1.date }, now: now).time(on: labels)
            guard seconds > 0 else { continue }
            h.total += seconds
            h.days += 1
            h.first = min(h.first ?? day, day)
            h.last = max(h.last ?? day, day)
            let month = MonthGrid.start(of: day)
            perMonth[month, default: (0, 0)].seconds += seconds
            perMonth[month, default: (0, 0)].days += 1
        }
        h.months = perMonth.map { Month(month: $0.key, seconds: $0.value.seconds, days: $0.value.days) }
            .sorted { $0.month > $1.month }
        return h
    }
}

/// Month calendar laid out in ISO weeks (Monday to Sunday).
enum MonthGrid {
    /// First day of the month containing `date`.
    static func start(of date: Date) -> Date {
        Calendar.current.dateInterval(of: .month, for: date)!.start
    }

    static func contains(_ month: Date, _ day: Date) -> Bool {
        Calendar.current.isDate(day, equalTo: month, toGranularity: .month)
    }

    /// Monday to Sunday of the ISO week containing `date`.
    static func week(of date: Date) -> [Date] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Calendar(identifier: .iso8601).dateInterval(of: .weekOfYear, for: date)!.start)
        return (0..<7).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }

    /// All days of the month containing `date`.
    static func days(of date: Date) -> [Date] {
        weeks(of: date).joined().filter { contains(date, $0) }
    }

    /// The weeks touching the month of `date`, seven days each, starting on Monday.
    static func weeks(of date: Date) -> [[Date]] {
        let cal = Calendar.current
        let first = start(of: date)
        let last = cal.date(byAdding: DateComponents(month: 1, day: -1), to: first)!
        var day = Calendar(identifier: .iso8601).dateInterval(of: .weekOfYear, for: first)!.start
        day = cal.startOfDay(for: day)
        var weeks: [[Date]] = []
        while day <= last {
            weeks.append((0..<7).map { cal.date(byAdding: .day, value: $0, to: day)! })
            day = cal.date(byAdding: .day, value: 7, to: day)!
        }
        return weeks
    }
}

/// Reminder when no label is assigned to the current time.
struct Reminder: Equatable {
    var enabled = true
    /// Remind after this many minutes without a label, and again every as many minutes.
    var minutes = 30
    /// Only between these times (minutes of the day).
    var from = 8 * 60
    var to = 18 * 60
    var weekdaysOnly = true

    static let intervals = [5, 10, 15, 20, 30, 45, 60, 90]

    enum Status: Equatable {
        case off
        /// Outside the time window or on a weekend.
        case outside
        /// The user is not at the Mac (presence detection on).
        case away
        /// A label runs, or a break, the end of the day or an absence.
        case assigned(Entry?)
        /// Without a label since `since`; the next reminder is due at `due`.
        case due(since: Date, due: Date)
    }

    /// `entries` of today; `last` is when the previous reminder was shown. With presence detection,
    /// `presence` is the span the user is in right now (nil: away) and the first span of today: no reminders
    /// while away, the day starts with the first presence, and after a break the interval starts anew.
    func status(entries: [Entry], now: Date, last: Date?,
                presence: (current: DateInterval?, firstToday: Date?)? = nil) -> Status {
        guard enabled else { return .off }
        let cal = Calendar.current
        if weekdaysOnly, cal.isDateInWeekend(now) { return .outside }
        let start = cal.startOfDay(for: now).addingTimeInterval(TimeInterval(from * 60))
        let end = cal.startOfDay(for: now).addingTimeInterval(TimeInterval(to * 60))
        guard now >= start, now < end else { return .outside }

        let current = entries.last { $0.date <= now }
        if let current, current.isStop || current.absence != nil || !current.label.isEmpty { return .assigned(current) }
        if let presence, presence.current == nil { return .away }
        // Nothing yet today counts from the start of the window (or the first presence); an unlabeled
        // entry from its start.
        let since = max(current?.date ?? start, start, presence?.firstToday ?? start)
        let base = max(since, last ?? since, presence?.current?.start ?? since)
        let due = base.addingTimeInterval(TimeInterval(minutes * 60))
        return due < end ? .due(since: since, due: due) : .outside
    }
}

/// An entry edited as one line of text, "09:00 #label comment": the time, then the entry's text.
/// Everything here works on UTF-16 offsets, like the text field.
struct EntryLine: Equatable {
    let line: String
    /// The time at the start as typed ("09:00", also "930" or a half-typed "9:"), "" if there is none.
    let timeText: String
    /// Where the entry's text starts: after the time and the spaces after it.
    let textStart: Int

    init(_ line: String) {
        self.line = line
        let ns = line as NSString
        // A first word that starts with a digit is the time, also when it is none ("15:mmentar" after deleting
        // "30 Ko" is a broken time, not a comment).
        var i = 0
        if ns.length > 0, let c = UnicodeScalar(ns.character(at: 0)), CharacterSet.decimalDigits.contains(c) {
            while i < ns.length, ns.character(at: i) != 0x20 { i += 1 }
        }
        timeText = ns.substring(to: i)
        var j = i
        while j < ns.length, ns.character(at: j) == 0x20 { j += 1 }
        textStart = j
    }

    /// "09:00 #label comment"
    static func format(_ date: Date, _ text: String) -> String {
        Fmt.time.string(from: date) + " " + text
    }

    /// The typed time, if it is one.
    var time: (hour: Int, minute: Int)? {
        timeText.isEmpty ? nil : Fmt.parseTime(timeText)
    }

    /// Something typed in the time's place that is no time.
    var badTime: Bool { !timeText.isEmpty && time == nil }

    /// Text that is neither a stop nor starts with a "#label": every entry has a label (an empty line is
    /// "unplanned" and fine).
    var missingLabel: Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != "#", !isStop else { return false }
        guard let tag = tagRange, tag.location == textStart else { return true }
        return label.isEmpty
    }

    /// The entry's text as typed.
    var text: String { (line as NSString).substring(from: textStart) }

    /// The text to store: trimmed, the label as a tag ("#Foo Bar" → "#foo Bar"), "pause"/"feierabend" (also typed
    /// in the app's language or as "#pause") as a stop.
    var entryText: String {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let stop = Rules.stop(t.hasPrefix("#") ? String(t.dropFirst()) : t) { return stop }
        guard let tag = tagRange else { return t }
        let ns = line as NSString
        let label = Rules.tag(ns.substring(with: NSRange(location: tag.location + 1, length: tag.length - 1)))
        let before = ns.substring(with: NSRange(location: textStart, length: tag.location - textStart))
        let after = ns.substring(from: NSMaxRange(tag))
        return (before + (label.isEmpty ? "" : "#" + label) + after).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "  ", with: " ")
    }

    /// The first word starting with "#" (like `Entry.tag`, but also a lone "#" being typed).
    var tagRange: NSRange? {
        let ns = line as NSString
        var i = textStart
        while i < ns.length {
            while i < ns.length, ns.character(at: i) == 0x20 { i += 1 }
            let start = i
            while i < ns.length, ns.character(at: i) != 0x20 { i += 1 }
            if i > start, ns.character(at: start) == 0x23 { return NSRange(location: start, length: i - start) }
        }
        return nil
    }

    var label: String {
        tagRange.map { Rules.tag((line as NSString).substring(with: $0)) } ?? ""
    }

    var isStop: Bool { Rules.stop(text.trimmingCharacters(in: .whitespaces)) != nil }

    /// The label being typed at `caret`: inside the first "#word", after the "#". The query is what is typed so far.
    func labelQuery(at caret: Int) -> (range: NSRange, query: String)? {
        guard let r = tagRange, caret > r.location, caret <= NSMaxRange(r) else { return nil }
        return (r, (line as NSString).substring(with: NSRange(location: r.location + 1, length: r.length - 1)))
    }

    /// The label replaced by `label` (or put in front of the text if there is none), with a space after it;
    /// the caret goes behind that space.
    func replacingLabel(with label: String) -> (line: String, caret: Int) {
        let ns = line as NSString
        let tag = "#" + label
        if let r = tagRange {
            let rest = ns.substring(from: NSMaxRange(r))
            let after = rest.hasPrefix(" ") ? rest : " " + rest
            let new = ns.replacingCharacters(in: r, with: tag)
            let head = (new as NSString).substring(to: r.location + (tag as NSString).length)
            return (head + after, (head as NSString).length + 1)
        }
        let head = ns.substring(to: textStart)
        let sep = head.isEmpty || head.hasSuffix(" ") ? "" : " "
        let new = head + sep + tag + " " + text
        return (new, (head + sep + tag).utf16.count + 1)
    }

    /// The text replaced by the stop `word` ("pause"), without "#"; a stop has no comment. The caret goes to the end.
    func replacingText(withStop word: String) -> (line: String, caret: Int) {
        let new = (line as NSString).substring(to: textStart) + word
        return (new, (new as NSString).length)
    }

    /// Backspace or Delete on a stop's word removes it as a whole, like one character: "pause" is one thing.
    static func deletingStop(_ line: String, replacing range: NSRange, with string: String) -> (line: String, caret: Int)? {
        let p = EntryLine(line)
        guard string.isEmpty, range.length == 1, p.isStop, range.location >= p.textStart else { return nil }
        let head = (line as NSString).substring(to: p.textStart)
        return (head, (head as NSString).length)
    }

    /// ⌥↑/⌥↓: the hour (caret in the hour) or the minutes in steps of 5, keeping the caret. nil without a time.
    func stepped(_ delta: Int, caret: Int) -> String? {
        guard let t = time else { return nil }
        let colon = (timeText as NSString).rangeOfCharacter(from: CharacterSet(charactersIn: ":.")).location
        let inHour = colon == NSNotFound ? caret <= 2 : caret <= colon
        var h = t.hour, m = t.minute
        if inHour {
            h = (h + delta + 24) % 24
        } else {
            let next = delta > 0 ? (m / 5 + 1) * 5 : ((m + 4) / 5 - 1) * 5
            if next >= 60 { h = (h + 1) % 24 } else if next < 0 { h = (h + 23) % 24 }
            m = (next + 60) % 60
        }
        let rest = (line as NSString).substring(from: (timeText as NSString).length)
        return String(format: "%02d:%02d", h, m) + rest
    }

    /// Typing one letter into an empty text starts a label: "09:00 " + "a" → "09:00 #a". The new line and caret,
    /// or nil to type normally.
    static func autoTag(_ line: String, replacing range: NSRange, with string: String) -> (line: String, caret: Int)? {
        guard string.count == 1, string.first!.isLetter else { return nil }
        let new = (line as NSString).replacingCharacters(in: range, with: string)
        let parsed = EntryLine(new)
        // Spaces after it don't count ("1130 " + " p" after typing over a selected time).
        guard parsed.text.trimmingCharacters(in: .whitespaces) == string, parsed.textStart == range.location else { return nil }
        let at = parsed.textStart
        return ((new as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "#"),
                at + 1 + (string as NSString).length)
    }
}

/// What a row is. A stop is a break or, as the last entry of a day, the end of day (stored as "pause"/
/// "feierabend" to match, see `Rules.namingStops`).
enum Kind { case task, pause, end }

/// An entry together with its derived kind and end.
struct Block: Identifiable {
    let entry: Entry
    let kind: Kind
    let end: Date?
    /// Last task of today that has started: runs until now.
    let running: Bool
    /// Same start time as the next entry.
    let conflict: Bool
    var id: UUID { entry.id }
    var duration: TimeInterval { end.map { $0.timeIntervalSince(entry.date) } ?? 0 }
    /// A last task without a stop that isn't running (past day or not started yet).
    var isOpen: Bool { kind == .task && end == nil }

    static func compute(_ entries: [Entry], now: Date) -> [Block] {
        entries.enumerated().map { i, e in
            let next = i + 1 < entries.count ? entries[i + 1] : nil
            let kind: Kind = !e.isStop ? .task : (next == nil ? .end : .pause)
            var end = next?.date
            var running = false
            if next == nil, kind == .task, Calendar.current.isDate(e.date, inSameDayAs: now), e.date <= now {
                end = now
                running = true
            }
            return Block(entry: e, kind: kind, end: end, running: running, conflict: next?.date == e.date)
        }
    }

    /// Working time: all tasks, including unlabeled ones, except those with an `uncounted` label (setting).
    static func worked(_ blocks: [Block], uncounted: Set<String> = []) -> TimeInterval {
        blocks.filter { $0.kind == .task && !uncounted.contains(Rules.tag($0.entry.label)) }
            .reduce(0) { $0 + max(0, $1.duration) }
    }

    static func paused(_ blocks: [Block]) -> TimeInterval {
        blocks.filter { $0.kind == .pause }.reduce(0) { $0 + max(0, $1.duration) }
    }
}

/// The day bar's time axis: from the first entry (or presence) to the end of the day's entries (or the last
/// presence), linear, so that a point on the bar is a time.
struct Timeline: Equatable {
    let start: Date
    let end: Date
    /// Where the bar ends because of the entries: end of day, now (running) or the last start (open).
    let entriesEnd: Date?
    /// Resolution in minutes: hovering shows and a click creates times to this step (setting).
    var step = 10

    static let steps = [1, 5, 10, 15, 30]

    /// nil when there is nothing to show: no entry with a duration and (with `presence`) no presence.
    static func make(_ blocks: [Block], presence: [DateInterval] = [], step: Int = 10) -> Timeline? {
        let timed = blocks.filter { $0.duration > 0 }
        var lo = timed.first?.entry.date
        var hi = timed.compactMap(\.end).max()
        let entriesEnd = hi
        // A span carried over from the evening before (cut at midnight) belongs to that day.
        let presence = presence.filter { $0.start != Calendar.current.startOfDay(for: $0.start) }
        if let a = presence.first?.start, let b = presence.map(\.end).max() {
            lo = min(lo ?? a, a)
            hi = max(hi ?? b, b)
        }
        guard let lo, let hi, hi > lo else { return nil }
        return Timeline(start: lo, end: hi, entriesEnd: entriesEnd, step: step)
    }

    var length: TimeInterval { end.timeIntervalSince(start) }

    /// Position 0…1 of a time on the bar.
    func fraction(_ d: Date) -> Double { d.timeIntervalSince(start) / length }

    /// Time at position 0…1 of the bar.
    func date(at fraction: Double) -> Date { start.addingTimeInterval(min(1, max(0, fraction)) * length) }

    /// Time at a position, to `step` minutes – where a click between entries creates one.
    func snapped(at fraction: Double) -> Date { Presence.round(date(at: fraction), minutes: step) }

    /// The entry starting at that minute, if there is one.
    static func entry(at d: Date, in entries: [Entry]) -> Entry? {
        entries.first { abs($0.date.timeIntervalSince(d)) < 60 }
    }

    /// What a click on the bar does.
    enum Target: Equatable {
        /// Go to this entry's row.
        case entry(Entry)
        /// A new entry at this time.
        case new(Date)
    }

    /// A click near the start of an entry (within `tolerance` of the bar's width) goes to that entry; one in
    /// between creates an entry at the time to `step` minutes, unless one starts at that minute already.
    func target(at fraction: Double, tolerance: Double, in entries: [Entry]) -> Target {
        let f = min(1, max(0, fraction))
        let near = entries.map { ($0, abs(self.fraction($0.date) - f)) }.filter { $0.1 <= tolerance }
        if let hit = near.min(by: { $0.1 < $1.1 }) { return .entry(hit.0) }
        let at = snapped(at: f)
        return Self.entry(at: at, in: entries).map { .entry($0) } ?? .new(at)
    }

    /// A drag on the bar: an activity from `start` to `end`.
    struct Span: Equatable {
        /// The drag started on this entry: it gets the end. nil: a new entry at `start`.
        let existing: Entry?
        let start: Date
        let end: Date
        /// The entry to add at `end`: what ran there before (so the activity resumes) or "pause";
        /// nil when an entry starts at `end` already.
        let next: String?
    }

    /// The span of a drag from `from` (the target where it started) to position `fraction`. The end snaps like a
    /// click and stops at the next entry, so nothing in between is covered; nil if it isn't after the start or
    /// starts on a stop.
    func span(from: Target, to fraction: Double, tolerance: Double, blocks: [Block]) -> Span? {
        let entries = blocks.map(\.entry)
        let existing: Entry?
        let start: Date
        switch from {
        case .entry(let e): (existing, start) = (e, e.date)
        case .new(let d): (existing, start) = (nil, d)
        }
        // A break or the end of the day has no end of its own.
        if existing?.isStop == true { return nil }
        var end: Date
        switch target(at: fraction, tolerance: tolerance, in: entries) {
        case .entry(let e): end = e.date
        case .new(let d): end = d
        }
        if let next = entries.first(where: { $0.date > start && $0.id != existing?.id }), next.date < end { end = next.date }
        guard end.timeIntervalSince(start) >= 60 else { return nil }
        guard Self.entry(at: end, in: entries) == nil else { return Span(existing: existing, start: start, end: end, next: nil) }
        // The block that ran at `end` before; the dragged entry itself doesn't resume.
        let before = blocks.last { $0.entry.date <= end }
        let resume = before.flatMap { $0.kind == .task && $0.entry.id != existing?.id ? $0.entry.text : nil }
        return Span(existing: existing, start: start, end: end, next: resume ?? "pause")
    }
}

enum Fmt {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static let weekday: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.setLocalizedDateFormatFromTemplate("EEEE")
        return f
    }()

    /// "Mittwoch, 14. Oktober"
    static let longDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return f
    }()

    /// "Oktober 2026"
    static let monthTitle: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.setLocalizedDateFormatFromTemplate("LLLLyyyy")
        return f
    }()

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.setLocalizedDateFormatFromTemplate("ddMMyyyy")
        return f
    }()

    /// Brutto-Tage: 1 BT = 8 h, two decimals.
    static func bt(_ seconds: TimeInterval) -> String {
        let number = String(format: "%.2f", seconds / (8 * 3600))
            .replacingOccurrences(of: ".", with: AppLanguage.code == "de" ? "," : AppLanguage.locale.decimalSeparator ?? ".")
        return L("%@ BT", number)
    }

    /// Seconds after midnight as time of day, "08:24".
    static func clock(_ seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        return String(format: "%02d:%02d", m / 60 % 24, m % 60)
    }

    /// "12.–18. Okt. 2026"
    static func dayRange(_ from: Date, _ to: Date) -> String {
        dayRangeFormatter.string(from: from, to: to)
    }

    private static let dayRangeFormatter: DateIntervalFormatter = {
        let f = DateIntervalFormatter()
        f.locale = AppLanguage.locale
        f.dateTemplate = "dMMMyyyy"
        return f
    }()

    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    /// Parses "9:05", "0905", "905" or "9" to hour and minute.
    static func parseTime(_ text: String) -> (hour: Int, minute: Int)? {
        let t = text.trimmingCharacters(in: .whitespaces)
        var h: Int?, m: Int?
        if let colon = t.firstIndex(where: { $0 == ":" || $0 == "." }) {
            h = Int(t[..<colon]); m = Int(t[t.index(after: colon)...])
        } else if let n = Int(t), t.count <= 4 {
            if t.count <= 2 { h = n; m = 0 } else { h = n / 100; m = n % 100 }
        }
        guard let h, let m, (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }
}

// MARK: - Presence

/// When the user was at the Mac: spans of input (or a running microphone), recorded every few seconds.
/// Only times are kept, nothing about what was done.
enum Presence {
    /// Without input for this long the user counts as away; shorter absences don't split a span (setting).
    static let awayAfter: TimeInterval = 3 * 60
    static let awayChoices = [1, 2, 3, 5, 10]

    /// One sample: the last input (or a running microphone) was at `lastInput`. Extends the last span up
    /// to it, or starts a new span there after an absence longer than `awayAfter`.
    static func record(_ spans: inout [DateInterval], lastInput: Date, awayAfter: TimeInterval = awayAfter) {
        if let last = spans.last, lastInput.timeIntervalSince(last.end) <= awayAfter, lastInput >= last.start {
            spans[spans.count - 1] = DateInterval(start: last.start, end: max(last.end, lastInput))
        } else if spans.last.map({ lastInput > $0.end }) ?? true {
            spans.append(DateInterval(start: lastInput, end: lastInput))
        }
    }

    /// Spans touching the day of `day`, cut to that day.
    static func spans(_ spans: [DateInterval], on day: Date) -> [DateInterval] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        return spans.compactMap { s in
            let a = max(s.start, start), b = min(s.end, end)
            return a < b ? DateInterval(start: a, end: b) : nil
        }
    }

    /// Present right now: the last input is less than `awayAfter` ago.
    static func isPresent(_ spans: [DateInterval], now: Date, awayAfter: TimeInterval = awayAfter) -> Bool {
        guard let last = spans.last else { return false }
        return now.timeIntervalSince(last.end) <= awayAfter
    }

    /// Absences of at least `minimum` between spans, after `after`.
    static func gaps(_ spans: [DateInterval], after: Date, minimum: TimeInterval) -> [DateInterval] {
        zip(spans, spans.dropFirst()).compactMap { a, b in
            let start = max(a.end, after)
            return b.start.timeIntervalSince(start) >= minimum ? DateInterval(start: start, end: b.start) : nil
        }
    }

    /// Rounded to `minutes` of local time (5 like the input row by default), also in time zones that are
    /// not a whole hour off UTC.
    static func round(_ d: Date, minutes: Int = 5) -> Date {
        let step = TimeInterval(max(1, minutes) * 60)
        let offset = TimeInterval(TimeZone.current.secondsFromGMT(for: d))
        let t = d.timeIntervalSinceReferenceDate + offset
        return Date(timeIntervalSinceReferenceDate: (t / step).rounded() * step - offset)
    }
}

/// What zeyt suggests from the presence: a start, a break, an end of day.
enum Proposal: Equatable {
    /// Present since `at`, nothing recorded today; `label` is the last work to continue.
    case start(at: Date, label: String?)
    /// Away `from`–`to` while `resume` ran: a break, then `resume` again.
    case pause(from: Date, to: Date, resume: Entry)
    /// The last entry of `day` is an open task; the user was last present at `at`.
    case endOfDay(at: Date)

    var isEndOfDay: Bool { if case .endOfDay = self { return true } else { return false } }

    private static let idFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return f
    }()

    /// Whether a proposal id is too old to be derived again (proposals look back a week): such ids need
    /// not be remembered as dismissed.
    static func isStale(id: String, now: Date) -> Bool {
        let parts = id.split(separator: "-")
        guard parts.count > 1, let day = idFormatter.date(from: parts[1] + "-0000") else { return true }
        return now.timeIntervalSince(day) > 9 * 86400
    }

    /// Identity, for not offering a dismissed proposal again.
    var id: String {
        let f = Self.idFormatter
        switch self {
        case .start(let at, _): return "start-" + String(f.string(from: at).prefix(8))
        // The resume entry by its time: entry ids are new after every reload of the log.
        case .pause(let from, _, let resume): return "pause-\(f.string(from: from))-\(f.string(from: resume.date))"
        case .endOfDay(let at): return "end-" + String(f.string(from: at).prefix(8))
        }
    }

    /// The entries that carry it out.
    var entries: [(Date, String)] {
        switch self {
        case .start(let at, let label): return [(at, label.map { "#" + $0 } ?? "")]
        case .pause(let from, let to, let resume): return [(from, "pause"), (to, resume.text)]
        case .endOfDay(let at): return [(at, "feierabend")]
        }
    }

    struct Settings {
        var start = true
        var breaks = true
        var endOfDay = true
        var minBreak: TimeInterval = 15 * 60
        var awayAfter = Presence.awayAfter
        /// Proposed times are rounded to this many minutes.
        var roundMinutes = 5
        /// Days the reminder works on (weekdays only, time window), for the start proposal.
        var reminder = Reminder()
    }

    /// The most pressing proposal, if any. `entries` are all entries, `spans` the presence.
    static func derive(entries: [Entry], spans: [DateInterval], now: Date, settings: Settings,
                       dismissed: Set<String> = []) -> Proposal? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        func open(_ p: Proposal?) -> Proposal? { p.flatMap { dismissed.contains($0.id) ? nil : $0 } }
        func round(_ d: Date) -> Date { Presence.round(d, minutes: settings.roundMinutes) }

        // An open task on a day before today (up to a week back) ends when the user was last there.
        // Absences (vacation, sick) last the whole day and need no end.
        if settings.endOfDay, let last = entries.last(where: { $0.date < today }), !last.isStop, last.absence == nil,
           today.timeIntervalSince(last.date) < 7 * 86400 {
            let day = Presence.spans(spans, on: last.date)
            // Rounding must not carry the end into the next day.
            let lastMinute = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: last.date))!.addingTimeInterval(-60)
            if let end = day.last?.end, end > last.date.addingTimeInterval(5 * 60),
               let p = open(.endOfDay(at: min(max(round(end), last.date.addingTimeInterval(5 * 60)), lastMinute))) {
                return p
            }
        }
        guard Presence.isPresent(spans, now: now, awayAfter: settings.awayAfter) else { return nil }
        let todays = entries.filter { cal.isDate($0.date, inSameDayAs: now) && $0.date <= now }
        let presentToday = Presence.spans(spans, on: now)

        if todays.isEmpty {
            guard settings.start else { return nil }
            let r = settings.reminder
            guard !(r.weekdaysOnly && cal.isDateInWeekend(now)),
                  now >= today.addingTimeInterval(TimeInterval(r.from * 60) - 2 * 3600),
                  now < today.addingTimeInterval(TimeInterval(r.to * 60)) else { return nil }
            // Presence in the night (working past midnight, a short check) is not the start of the day.
            let earliest = today.addingTimeInterval(TimeInterval(r.from * 60) - 2 * 3600)
            guard let first = presentToday.first(where: { $0.end > earliest }) else { return nil }
            let label = entries.last { $0.date < now && !$0.isStop && $0.absence == nil && !$0.label.isEmpty }?.label
            return open(.start(at: round(max(first.start, earliest)), label: label))
        }
        // A break while a task ran: the latest absence long enough, the user back now.
        guard settings.breaks, let current = todays.last, !current.isStop, current.absence == nil,
              let gap = Presence.gaps(presentToday, after: current.date, minimum: settings.minBreak).last else { return nil }
        // Rounding must not put the resume entry in the future.
        let from = round(gap.start), to = min(round(gap.end), cal.dateInterval(of: .minute, for: now)!.start)
        guard from > current.date, to > from else { return nil }
        return open(.pause(from: from, to: to, resume: current))
    }
}
