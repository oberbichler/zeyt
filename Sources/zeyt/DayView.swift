import SwiftUI

/// The popover: one day as a list of start points, editable in place (see docs of the UI concept).
struct DayView: View {
    @ObservedObject var store: EntryStore
    @ObservedObject var state: AppState
    @ObservedObject var tracker: PresenceTracker

    @State private var day = Calendar.current.startOfDay(for: Date()) {
        didSet { followsToday = Calendar.current.isDateInToday(day) }
    }
    /// Today was shown last: reopening shows today again, even on the next day.
    @State private var followsToday = true
    /// Input time; nil = follows "now" (rounded to 5 minutes).
    @State private var draftTime: Date?
    /// The input after its time, as typed ("#label comment").
    @State private var draftText = ""
    /// The input's time as typed while it differs from `draftTime` shown as "HH:mm" ("930", "9:"); nil = that.
    @State private var draftTimeText: String?
    /// The whole input as typed when it doesn't split into time and text (the space after the time deleted).
    @State private var draftRaw: String?
    @State private var inputFocused = false
    /// The row being edited, as typed; it is stored when the row is left (Enter, ↑/↓, a click elsewhere).
    @State private var rowEdit: RowEdit?
    @State private var ac: Ac?
    @State private var focusedKey: Key?
    @State private var focusTarget: FocusTarget?
    @State private var focusSeq = 0
    @State private var pendingCaret: FocusRequest.Caret = .end
    /// Programmatic focus (popover opened, entry started, ↑/↓) doesn't pop up the label list.
    @State private var quietUntil = Date.distantPast
    @State private var toast: Toast?
    @State private var pendingPaste: PendingPaste?
    @State private var pastingRange = false

    /// Open autocomplete list: which line, selected index, the label typed so far (`typed`: filter by it).
    struct Ac: Equatable {
        var key: Key
        var index: Int
        var typed: Bool
        var query = ""
    }

    struct RowEdit: Equatable {
        let id: UUID
        var line: String
    }

    enum Key: Hashable { case draft, row(UUID) }
    enum FocusTarget: Hashable { case draft, row(UUID) }

    struct Toast: Equatable {
        let text: String
        var undo: (() -> Void)?
        let id = UUID()
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    /// A paste that waits for "Ersetzen / Ergänzen" because target days already have entries.
    struct PendingPaste {
        let items: [DayText.Item]
        let days: [Date]
        let filled: Int
    }

    /// Everything derived for one render.
    struct Ctx {
        let now: Date
        let entries: [Entry]
        let blocks: [Block]
        let colors: [String: Color]
        let stats: [Rules.LabelStat]
        let draftDate: Date
        let resume: Entry?
        let conflicts: Set<Date>
    }

    private var isToday: Bool { Calendar.current.isDateInToday(day) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let ctx = makeCtx(now: context.date)
            VStack(spacing: 0) {
                header(ctx)
                Divider().opacity(0.6)
                dayBar(ctx)
                list(ctx)
                if let toast { toastView(toast) }
                if let p = pendingPaste {
                    PasteConfirmBar(pending: p, describe: shortDay) { mode in
                        pendingPaste = nil
                        if let mode { performPaste(p.items, on: p.days, mode: mode) }
                        focus(.draft)
                    }
                    .onAppear { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
                } else if pastingRange {
                    PasteRangeForm(start: Calendar.current.date(byAdding: .day, value: 1, to: day)!) { days in
                        pastingRange = false
                        if let days { paste(on: days) }
                        if pendingPaste == nil { focus(.draft) }
                    }
                    .onAppear { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
                } else {
                    inputBar(ctx)
                }
            }
            .frame(width: 360, height: 620)
            .background(Look.panel)
            .overlayPreferenceValue(AnchorKey.self) { anchor in suggestions(anchor, ctx) }
            .background(shortcuts)
        }
        .onAppear {
            focus(.draft)
        }
        .onChange(of: state.requestedDraftTime) {
            guard let t = state.requestedDraftTime else { return }
            state.requestedDraftTime = nil
            selectDay(t)
            draftTime = t
            focus(.draft)
        }
        .onChange(of: state.requestedDay) {
            guard let d = state.requestedDay else { return }
            selectDay(d)
            state.requestedDay = nil
        }
        .onChange(of: state.openCount) {
            // A day picked by hand stays picked; "today" follows the date (also past midnight).
            if let d = state.requestedDay {
                day = Calendar.current.startOfDay(for: d)
                state.requestedDay = nil
            } else if followsToday {
                day = Calendar.current.startOfDay(for: Date())
            }
            resetDraftTime()
            ac = nil
            pendingPaste = nil
            pastingRange = false
            focus(.draft)
        }
    }

    private func makeCtx(now: Date) -> Ctx {
        let entries = store.entries(on: day)
        let stats = store.labelStats
        let colors = Look.labelColors(stats)
        let draftDate = draftTime ?? Rules.roundedNow(now, on: day)
        let starts = entries.map(\.date)
        return Ctx(
            now: now, entries: entries, blocks: Block.compute(entries, now: now), colors: colors, stats: stats,
            draftDate: draftDate, resume: Rules.resume(entries, at: draftDate, now: now),
            conflicts: Set(starts.filter { d in starts.filter { $0 == d }.count > 1 }))
    }

    /// Labels left out of hours and BT, while that setting is on.
    private var uncounted: Set<String> { state.uncountedEnabled ? Set(store.uncounted) : [] }

    private func color(_ label: String, _ ctx: Ctx) -> Color {
        Look.labelColor(label, ctx.colors)
    }

    // MARK: Header

    private func header(_ ctx: Ctx) -> some View {
        let strip = stripDays(ctx.now)
        let week = weekDays(ctx.now)
        let weekTotal = week.reduce(0) { $0 + $1.worked }
        let dayTotal = Block.worked(ctx.blocks, uncounted: uncounted)
        return VStack(spacing: 10) {
            // Title centered; "Heute" and the gear in equally wide side slots.
            ZStack {
                Text(Fmt.longDay.string(from: day))
                    .font(.system(size: 14, weight: .semibold))
                HStack {
                    if !isToday {
                        Button { goToday() } label: {
                            Text(L("Heute"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .frame(height: 20)
                                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L("Zu heute springen"))
                    }
                    Spacer()
                    IconButton(systemImage: "calendar", help: L("Kalender (⌘K)")) { state.openCalendar() }
                    GearButton(unassigned: store.unassignedCount) { showMenu() }
                }
            }
            HStack(spacing: 0) {
                IconButton(systemImage: "chevron.left", help: L("Vortag (⌘[)")) { shiftDay(-1) }
                ForEach(Array(strip.enumerated()), id: \.element.id) { i, d in
                    let newWeek = i > 0 && Calendar.current.component(.weekday, from: d.date) == 2
                    if newWeek {
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 30)
                    }
                    WeekDayCell(day: d, selected: i == 3) { selectDay(d.date) }
                        .contextMenu {
                            Button(L("Tag kopieren")) { copyDay(d.date) }
                            Button(L("Einfügen")) { paste(on: [d.date]) }
                            Button(L("In mehrere Tage einfügen …")) { selectDay(d.date); pastingRange = true }
                        }
                }
                IconButton(systemImage: "chevron.right", help: L("Folgetag (⌘])")) { shiftDay(1) }
            }
            HStack(spacing: 0) {
                StatView(caption: isToday ? L("Heute") : L("Tag"), value: dayTotal)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 28)
                StatView(caption: L("KW %@", "\(Rules.isoWeek(day))"), value: weekTotal)
                    .help(weekAbsences(week))
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .padding(.horizontal, 8)
    }

    typealias WeekDay = DaySummary

    private func dayInfo(_ d: Date, _ now: Date) -> WeekDay {
        DaySummary.make(d, entries: store.entries(on: d), now: now, uncounted: uncounted)
    }

    /// Seven days with the selected one in the middle.
    private func stripDays(_ now: Date) -> [WeekDay] {
        (-3...3).map { dayInfo(Calendar.current.date(byAdding: .day, value: $0, to: day)!, now) }
    }

    /// Monday to Sunday of the selected day's ISO week.
    private func weekDays(_ now: Date) -> [WeekDay] {
        let start = Calendar(identifier: .iso8601).dateInterval(of: .weekOfYear, for: day)!.start
        return (0..<7).map { dayInfo(Calendar.current.date(byAdding: .day, value: $0, to: start)!, now) }
    }

    private func weekAbsences(_ week: [WeekDay]) -> String {
        var counts: [Absence: Int] = [:]
        for d in week { if let a = d.absence { counts[a, default: 0] += 1 } }
        let parts = Absence.allCases.compactMap { a in counts[a].map { L("%1$@× %2$@", "\($0)", a.title) } }
        return parts.isEmpty ? L("Keine Abwesenheiten in dieser Woche") : parts.joined(separator: " · ")
    }

    // MARK: Day bar

    @ViewBuilder
    private func dayBar(_ ctx: Ctx) -> some View {
        let presence = state.presenceEnabled ? tracker.spans(on: day) : []
        if let tl = Timeline.make(ctx.blocks, presence: state.timelineCoversPresence ? presence : [],
                                    step: state.timelineMinutes) {
            DayBar(timeline: tl, blocks: ctx.blocks, entries: ctx.entries, presence: presence,
                   presentNow: isToday && state.presenceEnabled && tracker.current(now: ctx.now) != nil,
                   color: { color($0, ctx) },
                   onClick: { barClick($0) },
                   onDrag: { barDrag($0) })
        }
    }

    /// Click on the day bar: near the start of an entry, its row; in between, a new, empty entry there.
    private func barClick(_ target: Timeline.Target) {
        ac = nil
        switch target {
        case .entry(let e):
            focus(.row(e.id))
        case .new(let at):
            guard Calendar.current.isDate(at, inSameDayAs: day),
                  let added = store.add(date: at, text: "", dedupe: false) else { return }
            focus(.row(added.id))
        }
    }

    /// Drag on the day bar: a new, empty entry from its start (or the entry it started on) up to its end;
    /// after it, what ran there before goes on (or a break).
    private func barDrag(_ span: Timeline.Span) {
        ac = nil
        let cal = Calendar.current
        guard cal.isDate(span.start, inSameDayAs: day), cal.isDate(span.end, inSameDayAs: day) else { return }
        let entry: Entry
        if let e = span.existing {
            entry = e
        } else {
            guard let added = store.add(date: span.start, text: "", dedupe: false) else { return }
            entry = added
        }
        if let next = span.next { store.add(date: span.end, text: next, dedupe: false) }
        focus(.row(entry.id))
    }

    // MARK: List

    private func list(_ ctx: Ctx) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 0) {
                if !state.notificationsAllowed, state.reminder.enabled {
                    NotificationsBanner()
                        .padding(.vertical, 4)
                }
                if let p = state.proposal, p.isEndOfDay || isToday {
                    ProposalBanner(proposal: p, apply: { state.applyProposal(p, nil) }, other: {
                        if case .start(let at, _) = p { state.requestedDraftTime = at }
                    }, dismiss: { state.dismissProposal(p) })
                    .padding(.vertical, 4)
                }
                if ctx.blocks.isEmpty {
                    VStack(spacing: 10) {
                        Text(L("Noch keine Einträge.\nLabel eingeben und Enter drücken."))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                        let source = store.lastWorkDay(before: day)
                        let sourceItems = source.flatMap { DayText.parse(DayText.make(store.entries(on: $0))) }
                        if let source, let sourceItems {
                            emptyDayButton(L("Wie %@ übernehmen", shortDay(source)), systemImage: "doc.on.doc",
                                           help: L("Alle Einträge von %@ mit gleichen Zeiten übernehmen", shortDay(source))) {
                                performPaste(sourceItems, on: [day], mode: .append)
                            }
                        }
                        // Skipped when it would do the same as the button above.
                        if let clip = DayClipboard.day, clip != sourceItems {
                            emptyDayButton(L("Kopierten Tag einfügen"), systemImage: "doc.on.clipboard",
                                           help: L("%@ Einträge aus der Zwischenablage einfügen (⌥⌘V)", "\(clip.count)")) {
                                performPaste(clip, on: [day], mode: .append)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                }
                ForEach(ctx.blocks) { b in row(b, ctx).id(b.id) }
                if !ctx.conflicts.isEmpty {
                    Text(L("Markierte Zeiten prüfen."))
                        .font(.system(size: 12))
                        .foregroundStyle(Look.warningText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
        .frame(maxHeight: .infinity)
        .onChange(of: focusSeq) {
            // A row reached with the arrow keys may be scrolled out of sight.
            switch focusTarget {
            case .row(let id): withAnimation { proxy.scrollTo(id) }
            default: break
            }
        }
        }
    }

    private func row(_ b: Block, _ ctx: Ctx) -> some View {
        let e = b.entry
        let conflict = ctx.conflicts.contains(e.date)
        let isLast = ctx.blocks.last?.id == b.id
        let key = Key.row(e.id)
        let line = rowLine(e)
        let editing = rowEdit?.id == e.id
        let parsed = EntryLine(line)
        let labelColor = color(editing ? parsed.label : e.label, ctx)
        let durText: String = b.kind == .end ? "" : b.isOpen ? L("offen") : Fmt.duration(max(0, b.duration))
        let durColor: Color = conflict ? Look.warningText
            : b.running || (isLast && b.kind == .task) ? .accentColor : b.kind == .pause ? .secondary : .primary

        return HoverRow(conflict: conflict) {
            HStack(spacing: 2) {
                EntryLineView(
                    line: line, textX: RowMetrics.textX, style: .row,
                    hint: hint(key, line, ctx),
                    marker: { KindDot(isTask: editing ? !parsed.isStop : b.kind == .task, color: labelColor) },
                    markerX: RowMetrics.dotX,
                    focus: request(.row(e.id)),
                    onChange: { line, caret in
                        rowEdit = RowEdit(id: e.id, line: line)
                        caretMoved(key, line, caret, textChanged: true)
                    },
                    onCaret: { caretMoved(key, rowLine(e), $0, textChanged: false) },
                    onEdit: { edit(key, $0, $1, $2, ctx) },
                    onCommand: { rowCommand(e, $0, $1, ctx) },
                    onFocusChange: { focused in
                        if !focused { commitRow(e.id) }
                        lineFocusChanged(key, focused)
                    })
                .anchorPreference(key: AnchorKey.self, value: .bounds) { ac?.key == key && !suggestions(for: key, ctx).isEmpty ? $0 : nil }
                Text(durText)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(durColor)
                    .frame(width: RowMetrics.durationWidth, alignment: .trailing)
                    .padding(.trailing, 2)
            }
        } actions: {
            if b.kind == .task {
                RowAction(systemImage: "plus.square.on.square", tint: .accentColor,
                          help: L("Duplizieren – startet zur Eingabezeit")) {
                    store.add(date: ctx.draftDate, text: e.text, dedupe: false)
                }
            }
            RowAction(systemImage: "trash", tint: Look.warningText, help: L("Eintrag löschen")) { delete(b) }
        }
    }

    // MARK: Input bar

    private func inputBar(_ ctx: Ctx) -> some View {
        let key = Key.draft
        let line = draftLine(ctx)
        let parsed = EntryLine(line)
        let endOfDay = Rules.stopIsEndOfDay(ctx.entries, at: ctx.draftDate)
        return VStack(spacing: 0) {
            Divider()
            // One capsule: time │ #label comment  + – one frame, one focus ring, concentric radii.
            HStack(spacing: 0) {
                EntryLineView(
                    line: line, textX: InputMetrics.textX, style: .input,
                    hint: hint(key, line, ctx),
                    marker: { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 16) },
                    markerX: InputMetrics.dividerX,
                    focus: request(.draft),
                    onChange: { line, caret in
                        draftChanged(line, ctx)
                        caretMoved(key, line, caret, textChanged: true)
                    },
                    onCaret: { caretMoved(key, draftLine(ctx), $0, textChanged: false) },
                    onEdit: { edit(key, $0, $1, $2, ctx) },
                    onCommand: { draftCommand($0, $1, ctx) },
                    onFocusChange: { focused in
                        inputFocused = focused
                        lineFocusChanged(key, focused)
                    })
                .padding(.leading, InputMetrics.leading)
                .help(L("Zeit, #label und Kommentar in einer Zeile · „pause“ oder „feierabend“ für einen Stopp · ⌥↑↓ ändert die Zeit"))
                .anchorPreference(key: AnchorKey.self, value: .bounds) { ac?.key == key && !suggestions(for: key, ctx).isEmpty ? $0 : nil }
                CircleButton(systemImage: "plus", size: 11, tint: .white, fill: .accentColor) {
                    submit(viaEnter: false, ctx)
                }
                .help(parsed.isStop ? (endOfDay ? L("Feierabend einfügen") : L("Pause einfügen"))
                      : parsed.label.isEmpty ? L("Unverplant einfügen") : L("Einfügen: #%@", parsed.label))
                .padding(.leading, 4)
                .padding(.trailing, 4)
            }
            .frame(height: 34)
            // Border and focus ring as stacked fills: strokes on a capsule leave artifacts at the ends.
            .background {
                let focused = inputEngaged
                ZStack {
                    if focused { Capsule().fill(Color.accentColor.opacity(0.3)).padding(-3) }
                    Capsule().fill(focused ? Color.accentColor : Color.primary.opacity(0.12))
                    Capsule().fill(Color(nsColor: .controlBackgroundColor)).padding(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        // Same as the panel, so the white/dark fields stand out like in the template.
        .background(Look.panel)
    }

    /// Focus ring only while working with the input: it is focused whenever the popover opens, so a resting,
    /// empty input keeps the plain border.
    private var inputEngaged: Bool {
        inputFocused && (!draftText.isEmpty || draftRaw != nil || draftTimeText != nil || ac?.key == .draft || draftTime != nil)
    }

    // MARK: Lines

    private func draftLine(_ ctx: Ctx) -> String {
        draftRaw ?? (draftTimeText ?? Fmt.time.string(from: ctx.draftDate)) + " " + draftText
    }

    private func rowLine(_ e: Entry) -> String {
        if let rowEdit, rowEdit.id == e.id { return rowEdit.line }
        // A stop in the app's language ("done"); which one it is follows from its place (`Rules.namingStops`).
        return EntryLine.format(e.date, e.isStop ? L(e.text).lowercased() : e.text)
    }

    /// The edit changes `e`: another time or text; any stop typed over a stop is the same stop.
    private func changes(_ e: Entry, date: Date, text: String) -> Bool {
        date != e.date || (text != e.text && !(e.isStop && Rules.stop(text) != nil))
    }

    private func line(_ key: Key, _ ctx: Ctx) -> String {
        switch key {
        case .draft: return draftLine(ctx)
        case .row(let id): return store.entries.first { $0.id == id }.map(rowLine) ?? ""
        }
    }

    private func setLine(_ key: Key, _ line: String, _ ctx: Ctx) {
        switch key {
        case .draft: draftChanged(line, ctx)
        case .row(let id): rowEdit = RowEdit(id: id, line: line)
        }
    }

    /// The input as typed: its time (a changed one is kept, the same as now goes on following the clock)
    /// and its text.
    private func draftChanged(_ line: String, _ ctx: Ctx) {
        let p = EntryLine(line)
        let ns = line as NSString
        let timeLength = (p.timeText as NSString).length
        guard timeLength > 0, ns.length > timeLength, ns.character(at: timeLength) == 0x20 else {
            draftRaw = line
            return
        }
        draftRaw = nil
        draftText = ns.substring(from: timeLength + 1)
        guard let t = p.time, let d = Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: day) else {
            draftTimeText = p.timeText
            return
        }
        if d != ctx.draftDate { draftTime = d }
        draftTimeText = p.timeText == Fmt.time.string(from: d) ? nil : p.timeText
    }

    private func resetDraftTime() {
        draftTime = nil
        draftTimeText = nil
        draftRaw = nil
    }

    /// The edited row is stored: its time if it is one, its text. Emptied completely, it stays as it was.
    private func commitRow(_ id: UUID) {
        guard let edit = rowEdit, edit.id == id else { return }
        rowEdit = nil
        guard let e = store.entries.first(where: { $0.id == id }),
              !edit.line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let p = EntryLine(edit.line)
        // A row needs its time and a label: anything else is no edit to keep.
        guard p.time != nil, !p.missingLabel else { return }
        var date = e.date
        if let t = p.time { date = Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: e.date)! }
        let text = p.entryText
        guard changes(e, date: date, text: text) else { return }
        if let problem = rowProblem(e, edit.line) { return showToast(problem) }
        store.update(Entry(id: id, date: date, text: text))
    }

    /// Why the edited row `line` can't replace `e` (nil if it can or is unchanged).
    private func rowProblem(_ e: Entry, _ line: String) -> String? {
        let p = EntryLine(line)
        guard let t = p.time else { return nil }
        let date = Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: e.date)!
        let text = p.entryText
        guard changes(e, date: date, text: text) else { return nil }
        return placementProblem(text, at: date, except: e.id)
    }

    /// Why an entry `text` can't start at `date` among the day's entries (without `except`), as a message.
    private func placementProblem(_ text: String, at date: Date, except: UUID? = nil) -> String? {
        let others = store.entries(on: date).filter { $0.id != except }
        switch Rules.placement(text, at: date, among: others) {
        case nil: return nil
        case .sameMinute(let d): return L("Um %@ beginnt schon ein Eintrag", Fmt.time.string(from: d))
        case .nothingRunning: return L("Davor läuft nichts, das Pause oder Feierabend beenden könnte")
        case .alreadyRunning(let d): return L("Das läuft schon seit %@", Fmt.time.string(from: d))
        }
    }

    /// Grey text after the line: the rest of the selected label, or what an empty line means.
    private func hint(_ key: Key, _ line: String, _ ctx: Ctx) -> LineHint? {
        let p = EntryLine(line)
        let length = (line as NSString).length
        if let ac, ac.key == key, ac.typed, let tag = p.tagRange, NSMaxRange(tag) == length {
            let items = suggestions(for: key, ctx)
            let i = selectedIndex(key, items)
            if i >= 0, items[i].label.lowercased().hasPrefix(ac.query.lowercased()) {
                return .init(text: String(items[i].label.dropFirst(ac.query.count)), offset: length)
            }
            return nil
        }
        let text = p.text.trimmingCharacters(in: .whitespaces)
        guard text.isEmpty || text == "#", p.time != nil else { return nil }
        let hash = text == "#" ? "" : "#"
        switch key {
        case .draft:
            if let r = ctx.resume { return .init(text: hash + r.label + "  " + L("Enter = fortsetzen"), offset: length) }
            return .init(text: hash + "label", offset: length)
        case .row:
            return .init(text: hash + L("unverplant"), offset: length)
        }
    }

    // MARK: Autocomplete

    private func suggestions(for key: Key, _ ctx: Ctx) -> [Rules.Suggestion] {
        guard let ac, ac.key == key else { return [] }
        let items = Rules.suggest(ac.typed ? ac.query : "", stats: ctx.stats, registry: store.labelInfo)
        return ac.typed ? Rules.withStops(items, query: ac.query) : items
    }

    /// The line with suggestion `s` taken: a label replaces the "#label", a stop the whole text.
    private func applying(_ s: Rules.Suggestion, to line: String) -> (line: String, caret: Int) {
        s.stop ? EntryLine(line).replacingText(withStop: s.label) : EntryLine(line).replacingLabel(with: Rules.tag(s.label))
    }

    private func selectedIndex(_ key: Key, _ items: [Rules.Suggestion]) -> Int {
        guard let ac, ac.key == key, !items.isEmpty else { return -1 }
        return min(ac.index, items.count - 1)
    }

    @ViewBuilder
    private func suggestions(_ anchor: Anchor<CGRect>?, _ ctx: Ctx) -> some View {
        if let anchor, let ac {
            let items = suggestions(for: ac.key, ctx)
            let selected = selectedIndex(ac.key, items)
            GeometryReader { geo in
                let r = geo[anchor]
                let width: CGFloat = 236
                // Under the label column.
                let x = min(max(8, r.minX + (ac.key == .draft ? InputMetrics.textX : RowMetrics.textX) - 8), geo.size.width - 8 - width)
                let height = CGFloat(items.count) * 41 + 66
                let below = ac.key != .draft && r.maxY + 4 + height <= geo.size.height - 8
                ZStack(alignment: .topLeading) {
                    Color.clear
                    SuggestionList(
                        heading: ac.typed && !ac.query.isEmpty ? L("Passende Labels") : L("Zuletzt verwendet"),
                        items: items.map {
                            $0.stop
                                ? .init(id: $0.id, title: $0.label, meta: $0.meta, color: nil,
                                        icon: Rules.stop($0.label) == "pause" ? "cup.and.saucer" : "moon")
                                : .init(id: $0.id, title: "#" + $0.label, meta: $0.meta,
                                        color: $0.isNew ? nil : color($0.label, ctx), isNew: $0.isNew,
                                        icon: LabelKind.of($0.label).isAbsence ? LabelKind.of($0.label).icon : nil)
                        },
                        selected: selected,
                        onPick: { pick(ac.key, items[$0], ctx) },
                        footer: (L("Labels verwalten …"), { state.openLabels() }))
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .alignmentGuide(.leading) { _ in -x }
                        .alignmentGuide(.top) { d in below ? -(r.maxY + 4) : d.height - (r.minY - 4) }
                }
            }
        }
    }

    /// The label list follows the caret: open while it is in the line's "#label", filtered by what is typed there.
    private func caretMoved(_ key: Key, _ line: String, _ caret: Int, textChanged: Bool) {
        if !textChanged, Date() < quietUntil { return }
        guard let q = EntryLine(line).labelQuery(at: caret) else {
            if ac?.key == key { ac = nil }
            return
        }
        let query = Rules.tag(q.query)
        if textChanged || ac?.key != key || ac?.query != query {
            ac = Ac(key: key, index: query.isEmpty ? -1 : 0, typed: !query.isEmpty, query: query)
        }
    }

    private func lineFocusChanged(_ key: Key, _ focused: Bool) {
        if focused {
            focusedKey = key
        } else {
            if focusedKey == key { focusedKey = nil }
            // Close a bit later, so that a click into the list still lands.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if focusedKey != key, ac?.key == key { ac = nil }
            }
        }
    }

    /// Rewrites what was just typed: Space after a label being typed takes the selected suggestion, a first
    /// letter starts a label ("#").
    private func edit(_ key: Key, _ old: String, _ range: NSRange, _ string: String, _ ctx: Ctx) -> (line: String, caret: Int)? {
        if string == " ", range.length == 0, let ac, ac.key == key, ac.typed,
           let q = EntryLine(old).labelQuery(at: range.location), range.location == NSMaxRange(q.range) {
            let items = suggestions(for: key, ctx)
            let i = selectedIndex(key, items)
            if i >= 0 {
                self.ac = nil
                return applying(items[i], to: old)
            }
        }
        if let r = EntryLine.deletingStop(old, replacing: range, with: string) { return r }
        return EntryLine.autoTag(old, replacing: range, with: string)
    }

    /// Keys for the open label list. Returns whether the key was handled.
    private func listCommand(_ key: Key, _ cmd: FieldCommand, _ ctx: Ctx) -> Bool {
        let items = suggestions(for: key, ctx)
        guard ac?.key == key, !items.isEmpty else { return false }
        let idx = selectedIndex(key, items)
        switch cmd {
        case .down: ac?.index = (idx + 1) % items.count
        case .up: ac?.index = idx <= 0 ? items.count - 1 : idx - 1
        case .enter, .tab, .rightAtEnd:
            guard idx >= 0 else {
                if cmd == .enter { ac = nil }
                return false
            }
            if cmd == .rightAtEnd, hint(key, line(key, ctx), ctx) == nil { return false }
            pick(key, items[idx], ctx)
        case .escape: ac = nil
        default: return false
        }
        return true
    }

    private func rowCommand(_ e: Entry, _ cmd: FieldCommand, _ caret: Int, _ ctx: Ctx) -> Bool {
        let key = Key.row(e.id)
        if listCommand(key, cmd, ctx) { return true }
        // Leaving by key with a missing or broken time or without a label would drop the edit: stay and say so.
        if [.enter, .newLineBelow, .up, .down, .tab, .backtab].contains(cmd), let edit = rowEdit, edit.id == e.id,
           EntryLine(edit.line).time == nil || EntryLine(edit.line).missingLabel {
            NSSound.beep()
            return true
        }
        if [.enter, .newLineBelow, .up, .down, .tab, .backtab].contains(cmd), let edit = rowEdit, edit.id == e.id,
           let problem = rowProblem(e, edit.line) {
            NSSound.beep()
            showToast(problem)
            return true
        }
        switch cmd {
        case .enter:
            endEditing()
        case .newLineBelow:
            commitRow(e.id)
            return insertBelow(e, ctx)
        case .escape:
            rowEdit = nil
            endEditing()
        case .up, .down, .tab, .backtab:
            return navigate(from: .row(e.id), cmd, caret, ctx)
        case .stepUp, .stepDown:
            step(key, cmd == .stepUp ? 1 : -1, caret, ctx)
        default:
            return false
        }
        return true
    }

    private func draftCommand(_ cmd: FieldCommand, _ caret: Int, _ ctx: Ctx) -> Bool {
        if listCommand(.draft, cmd, ctx) { return true }
        switch cmd {
        // The input bar is the new line already: Shift+Enter is Enter there.
        case .enter, .newLineBelow:
            submit(viaEnter: true, ctx)
        case .escape:
            guard !draftText.isEmpty || draftRaw != nil else { return false }
            draftText = ""
            draftRaw = nil
        case .up, .backtab:
            return navigate(from: .draft, cmd, caret, ctx)
        case .down, .tab:
            return true
        case .stepUp, .stepDown:
            step(.draft, cmd == .stepUp ? 1 : -1, caret, ctx)
        default:
            return false
        }
        return true
    }

    /// ⌥↑/⌥↓: the time of the line, in place.
    private func step(_ key: Key, _ delta: Int, _ caret: Int, _ ctx: Ctx) {
        guard let new = EntryLine(line(key, ctx)).stepped(delta, caret: caret) else { return NSSound.beep() }
        setLine(key, new, ctx)
    }

    /// Shift+Enter in a row: a new, empty line below it with its hour selected, ready for the time.
    private func insertBelow(_ e: Entry, _ ctx: Ctx) -> Bool {
        let next = ctx.entries.first { $0.date > e.date }?.date
        let date = Rules.insertTime(after: e.date, next: next, now: ctx.now)
        guard let added = store.add(date: date, text: "", dedupe: false) else { return false }
        ac = nil
        focus(.row(added.id), caret: .time)
        return true
    }

    /// A suggestion becomes the line's label; the caret goes behind it, ready for the comment.
    private func pick(_ key: Key, _ s: Rules.Suggestion, _ ctx: Ctx) {
        let r = applying(s, to: line(key, ctx))
        setLine(key, r.line, ctx)
        ac = nil
        focus(key == .draft ? .draft : { if case .row(let id) = key { return .row(id) }; return .draft }(), caret: .at(r.caret))
    }

    // MARK: Editing

    /// ▶ starts exactly what was typed (no label = unplanned); Enter on an empty line continues.
    private func submit(viaEnter: Bool, _ ctx: Ctx) {
        let p = EntryLine(draftLine(ctx))
        if p.badTime || p.missingLabel { return NSSound.beep() }
        var date = ctx.draftDate
        if let t = p.time { date = Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: day)! }
        var text = p.entryText
        if viaEnter, text.isEmpty, let r = Rules.resume(ctx.entries, at: date, now: ctx.now) {
            text = Entry.compose(label: r.label, description: r.title)
        }
        if let problem = placementProblem(EntryStore.clean(text), at: date) {
            NSSound.beep()
            return showToast(problem)
        }
        store.add(date: date, text: text, dedupe: false)
        draftText = ""
        resetDraftTime()
        ac = nil
        // Enter: the time selected, for the next entry; ▶ leaves the input ready for a label.
        focus(.draft, caret: viaEnter ? .time : .end)
    }

    private func delete(_ b: Block) {
        let e = b.entry
        let time = Fmt.time.string(from: e.date)
        let text = switch b.kind {
        case .task: L("%1$@ %2$@ gelöscht", e.label.isEmpty ? L("unverplant") : "#" + e.label, time)
        case .pause: L("Pause %@ gelöscht", time)
        case .end: L("Feierabend %@ gelöscht", time)
        }
        store.delete(e)
        showToast(text) { store.restore(e) }
    }

    private func showToast(_ text: String, undo: (() -> Void)? = nil) {
        let t = Toast(text: text, undo: undo)
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if toast == t { toast = nil } }
    }

    // MARK: Copy & paste days

    /// "Mo 12.10."
    private func shortDay(_ d: Date) -> String {
        DayNames.short(d)
    }

    private func copyDay(_ d: Date) {
        let entries = store.entries(on: d)
        guard !entries.isEmpty else { return showToast(L("%@ hat keine Einträge", shortDay(d))) }
        DayClipboard.copy(entries)
        showToast(L("%1$@ kopiert · %2$@ Einträge", shortDay(d), "\(entries.count)"))
    }

    /// Pastes the clipboard; asks first if a target day already has entries.
    private func paste(on days: [Date]) {
        guard let items = DayClipboard.items else {
            return showToast(L("Zwischenablage enthält keinen Tag (Zeilen wie „08:00 #label“)"))
        }
        guard !days.isEmpty else { return showToast(L("Keine Tage im Zeitraum")) }
        let filled = days.filter { !store.entries(on: $0).isEmpty }.count
        if filled == 0 {
            performPaste(items, on: days, mode: .append)
        } else {
            ac = nil
            pendingPaste = PendingPaste(items: items, days: days, filled: filled)
        }
    }

    private func performPaste(_ items: [DayText.Item], on days: [Date], mode: EntryStore.PasteMode) {
        let result = store.paste(items, on: days, mode: mode)
        guard !result.added.isEmpty else { return showToast(L("Nichts eingefügt – alle Tage hatten schon Einträge")) }
        if days.count == 1 { selectDay(days[0]) }
        let pasted = Set(result.added.map { Calendar.current.startOfDay(for: $0.date) }).count
        showToast(pasted == 1 ? L("%@ eingefügt", shortDay(result.added[0].date)) : L("In %@ Tage eingefügt", "\(pasted)")) {
            store.undo(result)
        }
    }

    /// For an empty day: take over the last day with work.
    private func emptyDayButton(_ title: String, systemImage: String, help: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func toastView(_ t: Toast) -> some View {
        HStack(spacing: 8) {
            Text(t.text).lineLimit(1).truncationMode(.tail)
            Spacer()
            if let undo = t.undo {
                Button(L("Rückgängig")) {
                    undo()
                    toast = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 0.39, green: 0.82, blue: 1))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            } else {
                Color.clear.frame(width: 1, height: 26)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.white)
        .padding(.leading, 12)
        .padding(.vertical, 2)
        .padding(.trailing, 2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.16).opacity(0.92)))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    // MARK: Focus & navigation

    private func focus(_ target: FocusTarget, caret: FocusRequest.Caret = .end) {
        quietUntil = Date().addingTimeInterval(0.3)
        focusSeq += 1
        focusTarget = target
        pendingCaret = caret
    }

    /// ↑/↓ go to the line above or below with the caret at the same place, like in a text; Tab and Shift+Tab
    /// to its end. The input bar is the last line.
    private func navigate(from target: FocusTarget, _ cmd: FieldCommand, _ caret: Int, _ ctx: Ctx) -> Bool {
        let lines: [FocusTarget] = ctx.blocks.map { .row($0.entry.id) } + [.draft]
        guard let i = lines.firstIndex(of: target) else { return false }
        let tab = cmd == .tab || cmd == .backtab
        let j = cmd == .up || cmd == .backtab ? i - 1 : i + 1
        // Tab stays in the list instead of jumping to some other control.
        guard lines.indices.contains(j) else { return tab }
        focus(lines[j], caret: tab ? .end : .at(caret))
        return true
    }

    private func request(_ target: FocusTarget) -> FocusRequest? {
        focusTarget == target ? FocusRequest(id: focusSeq, caret: pendingCaret) : nil
    }

    private func endEditing() {
        ac = nil
        // The window with the field being edited (the popover is key, except in UI tests).
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.firstResponder is NSTextView }
        window?.makeFirstResponder(nil)
    }

    private func shiftDay(_ delta: Int) {
        ac = nil
        resetDraftTime()
        pendingPaste = nil
        day = Calendar.current.date(byAdding: .day, value: delta, to: day)!
    }

    private func selectDay(_ date: Date) {
        ac = nil
        resetDraftTime()
        day = Calendar.current.startOfDay(for: date)
    }

    private func goToday() {
        ac = nil
        resetDraftTime()
        day = Calendar.current.startOfDay(for: Date())
    }

    // MARK: Menu

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let unassigned = store.unassignedCount
        let labels = MenuItem.make(L("Labels verwalten …"), key: "l", symbol: "tag") { state.openLabels() }
        // The system badge for the labels without account or project.
        if unassigned > 0 { labels.badge = NSMenuItemBadge(string: L("%@ offen", "\(unassigned)")) }
        menu.addItem(labels)
        menu.addItem(MenuItem.make(L("Kalender"), key: "k", symbol: "calendar") { state.openCalendar() })
        menu.addItem(.separator())
        let copy = MenuItem.make(L("Tag kopieren"), key: "c", symbol: "doc.on.doc") { copyDay(day) }
        copy.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(copy)
        let pasteItem = MenuItem.make(L("Einfügen"), key: "v", symbol: "doc.on.clipboard") { paste(on: [day]) }
        pasteItem.keyEquivalentModifierMask = [.command, .option]
        pasteItem.isEnabled = DayClipboard.items != nil
        menu.addItem(pasteItem)
        menu.addItem(MenuItem.make(L("In mehrere Tage einfügen …"), symbol: "calendar.badge.plus") { pastingRange = true })
        menu.addItem(.separator())
        menu.addItem(MenuItem.make(L("%@ exportieren …", Fmt.monthTitle.string(from: day)), key: "e",
                                   symbol: "square.and.arrow.up") { state.export(day) })
        let agent = MenuItem.make(L("Agent verbinden …"), symbol: "sparkles") { state.connectAgent() }
        agent.toolTip = L("Claude Code o. Ä. per MCP anbinden – der Agent kann dann Einträge lesen und bearbeiten.")
        menu.addItem(agent)
        menu.addItem(.separator())
        // Like an app menu: about and settings together, quit last.
        menu.addItem(MenuItem.make(L("Über zeyt"), symbol: "info.circle") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        })
        menu.addItem(MenuItem.make(L("Einstellungen …"), key: ",", symbol: "gearshape") { state.openSettings() })
        menu.addItem(.separator())
        menu.addItem(MenuItem.make(L("Beenden"), key: "q", symbol: "power") { NSApp.terminate(nil) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// Keyboard shortcuts of the menu, active while the popover is key.
    private var shortcuts: some View {
        Group {
            Button("") { state.openLabels() }.keyboardShortcut("l")
            Button("") { state.openCalendar() }.keyboardShortcut("k")
            Button("") { state.openSettings() }.keyboardShortcut(",")
            Button("") { state.export(day) }.keyboardShortcut("e")
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q")
            Button("") { shiftDay(-1) }.keyboardShortcut("[")
            Button("") { shiftDay(1) }.keyboardShortcut("]")
            Button("") { copyDay(day) }.keyboardShortcut("c", modifiers: [.command, .option])
            Button("") { paste(on: [day]) }.keyboardShortcut("v", modifiers: [.command, .option])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }
}
