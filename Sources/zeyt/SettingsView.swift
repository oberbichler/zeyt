import SwiftUI

/// Settings in tabs: general (menu bar, login item, timeline, hours), reminder, presence detection, suggestions,
/// export script, agent access. Each tab stays short enough for small screens.
struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var api: AgentAPI
    @ObservedObject var store: EntryStore
    @ObservedObject var tracker: PresenceTracker
    @State private var confirmClear = false
    @State private var newUncounted = ""

    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            general.tabItem { Label(L("Allgemein"), systemImage: "gearshape") }.tag("general")
            reminder.tabItem { Label(L("Erinnerung"), systemImage: "bell") }.tag("reminder")
            presence.tabItem { Label(L("Anwesenheit"), systemImage: "figure.stand") }.tag("presence")
            proposals.tabItem { Label(L("Vorschläge"), systemImage: "lightbulb") }.tag("proposals")
            Form { ExportSettings(store: store) }
                .formStyle(.grouped)
                .tabItem { Label(L("Export"), systemImage: "square.and.arrow.up") }.tag("export")
            agent.tabItem { Label(L("Agent"), systemImage: "sparkles") }.tag("agent")
        }
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func addUncounted(_ input: String) {
        let label = Rules.tag(input)
        if !label.isEmpty { store.setCounts(false, for: label) }
        newUncounted = ""
    }

    private var general: some View {
        Form {
            Section(L("Allgemein")) {
                Toggle(L("Bei Anmeldung starten"), isOn: Binding(get: { state.launchAtLogin }, set: { state.launchAtLogin = $0 }))
                Toggle(L("Laufende Tätigkeit in der Menüleiste zeigen"), isOn: $state.showInMenuBar)
            }

            Section {
                Picker(L("Auflösung"), selection: $state.timelineMinutes) {
                    ForEach(Timeline.steps, id: \.self) {
                        Text($0 == 1 ? L("Minute genau") : L("%@ Minuten", "\($0)")).tag($0)
                    }
                }
                Toggle(L("Über die ganze Anwesenheit des Tages"), isOn: $state.timelineCoversPresence)
                    .disabled(!state.presenceEnabled)
            } header: {
                Text(L("Zeitleiste"))
            } footer: {
                Text(L("Zeigst du auf die Leiste über den Einträgen, erscheint die Uhrzeit in dieser Auflösung. Ein Klick am Beginn eines Eintrags springt in seine Zeile, dazwischen legt er einen Eintrag zu dieser Zeit an. Mit Anwesenheitserkennung reicht die Leiste auf Wunsch von der ersten bis zur letzten Anwesenheit."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle(L("Labels nicht mitzählen"), isOn: $state.uncountedEnabled)
                if state.uncountedEnabled {
                    ForEach(store.uncounted, id: \.self) { label in
                        HStack {
                            let kind = store.kind(label)
                            if kind.isAbsence {
                                Image(systemName: kind.icon).foregroundStyle(kind.color).frame(width: 18)
                            }
                            Text("#" + label)
                            Spacer()
                            Button { store.setCounts(true, for: label) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help(L("Wieder mitzählen"))
                        }
                    }
                    HStack {
                        TextField("", text: $newUncounted, prompt: Text(L("#label hinzufügen")))
                            .labelsHidden()
                            .onSubmit { addUncounted(newUncounted) }
                        let candidates = store.labels.filter { store.counts($0) }
                        if !candidates.isEmpty {
                            Menu {
                                ForEach(candidates, id: \.self) { label in Button("#" + label) { addUncounted(label) } }
                            } label: {
                                Image(systemName: "plus.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .help(L("Verwendetes Label wählen"))
                        }
                    }
                }
            } header: {
                Text(L("Stunden und BT"))
            } footer: {
                Text(L("Die Zeit dieser Labels zählt nicht zu den Stunden und BT von Tag, Woche und Wochenleiste. Abwesenheiten zählen anfangs nicht; Art und „Zählt“ lassen sich auch im Fenster „Labels“ einstellen. Ausgeschaltet zählt alles. Der Export entscheidet im Skript selbst."))
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
    }

    private var reminder: some View {
        Form {
            Section {
                Toggle(L("Erinnern, wenn der aktuellen Zeit kein Label zugeordnet ist"), isOn: $state.reminder.enabled)
                if state.reminder.enabled {
                    Picker(L("Erinnern nach"), selection: $state.reminder.minutes) {
                        ForEach(Reminder.intervals, id: \.self) { Text(L("%@ Minuten", "\($0)")).tag($0) }
                    }
                    HStack {
                        Text(L("Nur zwischen"))
                        Spacer()
                        MinutePicker(minutes: $state.reminder.from)
                        Text(L("und"))
                        MinutePicker(minutes: $state.reminder.to)
                    }
                    Toggle(L("Nur Montag bis Freitag"), isOn: $state.reminder.weekdaysOnly)
                    if !state.notificationsAllowed {
                        HStack {
                            Label(L("Mitteilungen für zeyt sind nicht erlaubt – Erinnerungen erscheinen nicht."), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button(L("Erlauben …")) { Notifier.openSystemSettings() }
                        }
                    }
                    HStack {
                        Text(Self.describe(state.reminderStatus))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Jetzt erinnern")) { state.promptNow() }
                            .help(L("Zeigt die Erinnerung sofort, zum Ausprobieren"))
                    }
                }
            } header: {
                Text(L("Erinnerung"))
            } footer: {
                Text(L("Erinnert, solange heute noch nichts eingetragen ist oder der laufende Eintrag kein Label hat – zuerst nach der eingestellten Zeit, dann im selben Abstand. Keine Erinnerung während einer Pause, nach Feierabend und bei Urlaub, Krank oder Kind krank."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if state.presenceEnabled {
                Section {
                    Toggle(L("Erinnerung an Anwesenheit ausrichten"), isOn: $state.remindersFollowPresence)
                } footer: {
                    Text(L("Keine Erinnerung, solange du weg bist; der Tag beginnt mit deiner ersten Anwesenheit, und nach einer Pause läuft der Abstand neu."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var proposals: some View {
        Form {
            if state.presenceEnabled {
                Section {
                    Toggle(L("Arbeitsbeginn vorschlagen"), isOn: $state.proposeStart)
                    Toggle(L("Pausen vorschlagen"), isOn: $state.proposeBreaks)
                    if state.proposeBreaks {
                        Picker(L("Pause ab"), selection: $state.breakMinutes) {
                            ForEach(AppState.breakChoices, id: \.self) { Text(L("%@ Minuten weg", "\($0)")).tag($0) }
                        }
                        Picker(L("Pausen eintragen"), selection: $state.autoBreaks) {
                            Text(L("Nachfragen")).tag(false)
                            Text(L("Automatisch, mit Rückgängig")).tag(true)
                        }
                    }
                    Toggle(L("Vergessenen Feierabend vorschlagen"), isOn: $state.proposeEndOfDay)
                    Picker(L("Zeiten runden auf"), selection: $state.roundMinutes) {
                        ForEach(AppState.roundChoices, id: \.self) {
                            Text($0 == 1 ? L("Minute genau") : L("%@ Minuten", "\($0)")).tag($0)
                        }
                    }
                    Toggle(L("Vorschläge auch als Mitteilung"), isOn: $state.proposalNotifications)
                } header: {
                    Text(L("Vorschläge"))
                } footer: {
                    Text(L("Vorschläge erscheinen oben im Popover. Arbeitsbeginn nur an Tagen und Zeiten der Erinnerung; „Ignorieren“ und „War Arbeit“ gelten für diesen einen Vorschlag."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section {
                    HStack {
                        Text(L("Vorschläge kommen aus der Anwesenheitserkennung."))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Einschalten")) { state.presenceEnabled = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var presence: some View {
        Form {
            Section {
                Toggle(L("Anwesenheit erkennen"), isOn: $state.presenceEnabled)
                if state.presenceEnabled {
                    Picker(L("Als weg gilt nach"), selection: $state.awayMinutes) {
                        ForEach(Presence.awayChoices, id: \.self) {
                            Text($0 == 1 ? L("1 Minute ohne Eingabe") : L("%@ Minuten ohne Eingabe", "\($0)")).tag($0)
                        }
                    }
                    Toggle(L("Mikrofon in Benutzung zählt als anwesend (Calls)"), isOn: $state.microphoneCounts)
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(presenceStatus(context.date)).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(L("Erkennen"))
            } footer: {
                Text(L("zeyt merkt sich, wann du am Mac bist: Maus, Tastatur und laufendes Mikrofon zählen, gesperrter Bildschirm und Ruhezustand nicht. Kürzere Abwesenheiten als eingestellt gelten als durchgehend anwesend."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker(L("Aufbewahren"), selection: $state.presenceKeepDays) {
                    ForEach(AppState.keepChoices, id: \.self) { Text(L("%@ Tage", "\($0)")).tag($0) }
                }
                HStack {
                    Text(L("Nur Zeiten, lokal in activity.csv"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Anwesenheit löschen …")) { confirmClear = true }
                }
            } header: {
                Text(L("Daten"))
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L("Alle aufgezeichneten Anwesenheiten löschen?"), isPresented: $confirmClear) {
            Button(L("Löschen"), role: .destructive) { state.clearPresence() }
        } message: {
            Text(L("Einträge im Log bleiben unverändert."))
        }
    }

    private func presenceStatus(_ now: Date) -> String {
        let today = Fmt.duration(tracker.total(on: now))
        if let current = tracker.current(now: now) {
            return L("Gerade am Mac seit %1$@ · heute %2$@ h", Fmt.time.string(from: current.start), today)
        }
        if let last = tracker.spans.last, Calendar.current.isDateInToday(last.end) {
            return L("Gerade nicht am Mac · zuletzt %1$@ · heute %2$@ h", Fmt.time.string(from: last.end), today)
        }
        return L("Heute noch nicht am Mac erkannt")
    }

    static func describe(_ status: Reminder.Status) -> String {
        switch status {
        case .off: return L("Erinnerung aus")
        case .outside: return L("Gerade außerhalb der Erinnerungszeit")
        case .away: return L("Gerade nicht am Mac – keine Erinnerung")
        case .assigned(let e):
            guard let e else { return L("Keine Erinnerung nötig") }
            if e.isStop { return e.isEndOfDay ? L("Feierabend – keine Erinnerung") : L("Pause – keine Erinnerung") }
            if let a = e.absence { return L("%@ – keine Erinnerung", a.title) }
            return L("#%@ läuft – keine Erinnerung nötig", e.label)
        case .due(let since, let due):
            return L("Ohne Label seit %1$@ · Erinnerung um %2$@", Fmt.time.string(from: since), Fmt.time.string(from: due))
        }
    }

    private var agent: some View {
        Form {
            Section {
                Toggle(L("Agent-Zugriff über MCP"), isOn: Binding(get: { api.enabled }, set: { api.enabled = $0 }))
                if let error = api.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                } else if api.enabled {
                    Label(L("Läuft auf %@", "\(api.baseURL)"), systemImage: "circle.fill").foregroundStyle(.green)
                }
                if api.enabled {
                    Picker(L("Tools für den Agent"), selection: Binding(
                        get: { MCP.ToolSet.current() },
                        set: { UserDefaults.standard.set($0.rawValue, forKey: MCP.ToolSet.key); api.objectWillChange.send() })) {
                        Text(L("Kompakt – spart Tokens")).tag(MCP.ToolSet.compact)
                        Text(L("Einzeln – jede Funktion ein Tool")).tag(MCP.ToolSet.full)
                    }
                    .help(L("Kompakt: zwei Tools, die Anleitung holt der Agent erst bei Bedarf. Einzeln: alle Tools mit Beschreibung, kostet in jeder Sitzung mehr Tokens. Gilt ab der nächsten Sitzung des Agents."))
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Einmal im Terminal ausführen:"))
                        ForEach(MCP.setupCommands(executable: api.executable), id: \.agent) { item in
                            CopyRow(title: item.agent, text: item.command)
                        }
                    }
                    HStack {
                        Button(L("Token kopieren")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(api.token, forType: .string)
                        }
                        .help(L("Für eigene Skripte: Authorization: Bearer <Token> an %@", api.baseURL))
                        Button(L("Token neu erzeugen")) { api.regenerateToken() }
                            .help(L("Skripte mit dem alten Token verlieren den Zugriff; MCP liest ihn selbst."))
                    }
                }
            } header: {
                Text(L("Agent"))
            } footer: {
                Text(L("Ein KI-Agent (z. B. Claude Code) kann per MCP Einträge lesen und bearbeiten. Einmal einrichten, dann im Agent z. B. „trag in zeyt ein: 9–12 Uhr #alpha“ schreiben. zeyt startet bei Bedarf von selbst."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $api.instructions)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 90)
                    if api.instructions.isEmpty {
                        Text(L("z. B. „Meetings immer auf #intern buchen, Kommentare auf Englisch, vor jeder Änderung fragen.“"))
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 1)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            } header: {
                Text(L("Hinweise für den Agent"))
            } footer: {
                Text(L("Der Agent liest sie beim Verbinden mit der Anleitung; sie gehen den Standardregeln vor. Nur für dich, sie bleiben lokal."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// A title and a one-line command with a copy button.
private struct CopyRow: View {
    let title: String
    let text: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption).foregroundStyle(.secondary)
                .frame(width: 80, alignment: .leading)
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(L("Kopieren"))
        }
    }
}

/// Time of day as minutes since midnight, edited as hours and minutes.
struct MinutePicker: View {
    @Binding var minutes: Int

    var body: some View {
        DatePicker("", selection: Binding(
            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes * 60)) },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes = c.hour! * 60 + c.minute!
            }), displayedComponents: .hourAndMinute)
            .labelsHidden()
            .datePickerStyle(.field)
            .fixedSize()
    }
}
