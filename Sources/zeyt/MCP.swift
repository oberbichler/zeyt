import AppKit

/// Model Context Protocol (JSON-RPC 2.0) for agents, transport independent.
///
/// Agents start `zeyt --mcp` (`MCPBridge`, stdio); it answers the static requests itself and forwards tool
/// calls to `POST /mcp` of the running app, which runs them through the REST handler (`AgentAPI`).
/// Every tool is one REST endpoint, so both share validation and results.
enum MCP {
    /// Protocol revisions this server speaks, newest first.
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// Revision used when the client asks for one we don't know.
    static let fallbackVersion = "2025-06-18"
    static let parseError = -32700
    static let methodNotFound = -32601
    static let invalidParams = -32602

    static func response(id: Any, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    /// A tool result with one text block; errors are results too, so the agent can read and react to them.
    static func toolResult(_ text: String, isError: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    /// What `tools/list` offers. Compact (the default) is two tools and a short server description, so an agent
    /// pays few tokens until it uses zeyt; the docs come with `zeyt_read {"what": "help"}`. Full lists every
    /// operation as its own tool with its schema.
    enum ToolSet: String {
        case compact, full
        static let key = "mcpTools"
        static func current(_ defaults: UserDefaults = .standard) -> ToolSet {
            ToolSet(rawValue: defaults.string(forKey: key) ?? "") ?? .compact
        }
    }

    enum Route {
        /// Answered without the app (or nothing to answer: notifications, responses).
        case reply([String: Any]?)
        /// A tool call: needs the app.
        case tool(id: Any, name: String, arguments: [String: Any])
    }

    /// `own`: the user's instructions for agents (settings).
    static func route(_ msg: [String: Any], toolSet: ToolSet, own: @autoclosure () -> String, now: Date = Date()) -> Route {
        guard let method = msg["method"] as? String, let id = msg["id"], !(id is NSNull) else { return .reply(nil) }
        let params = msg["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) -> Route { .reply(response(id: id, result: result)) }
        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = protocolVersions.contains(requested) ? requested : fallbackVersion
            let info = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
            return ok([
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "zeyt", "title": "zeyt", "version": info],
                "instructions": toolSet == .compact ? compactInstructions(own: own()) : instructions(own: own(), now: now),
            ])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": toolSet == .compact ? compactDefinitions : tools.map(\.definition)])
        case "prompts/list": return ok(["prompts": []])
        case "resources/list": return ok(["resources": []])
        case "resources/templates/list": return ok(["resourceTemplates": []])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return .reply(error(id: id, code: invalidParams, message: "params.name missing"))
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            // The docs need no app.
            if name == readTool, arguments["what"] as? String == "help" {
                return ok(toolResult(guide(own: own(), now: now)))
            }
            return .tool(id: id, name: name, arguments: arguments)
        default:
            return .reply(error(id: id, code: methodNotFound, message: "method not found: \(method)"))
        }
    }

    // MARK: Tools

    struct Tool {
        let name: String
        let description: String
        /// REST method and path below /api; `{x}` is taken from the argument x.
        let method: String
        let path: String
        let properties: [String: [String: Any]]
        var required: [String] = []

        var readOnly: Bool { method == "GET" }

        var definition: [String: Any] {
            var schema: [String: Any] = ["type": "object", "properties": properties, "additionalProperties": false]
            if !required.isEmpty { schema["required"] = required }
            return ["name": name, "description": description, "inputSchema": schema,
                    "annotations": ["readOnlyHint": readOnly, "destructiveHint": method == "DELETE" || method == "PATCH"]]
        }

        struct Invalid: Error { let message: String }

        /// The REST request for these arguments; `Invalid` carries a message for the agent.
        func request(_ args: [String: Any], token: String) throws(Invalid) -> HTTPRequest {
            let unknown = Set(args.keys).subtracting(properties.keys)
            guard unknown.isEmpty else {
                throw Invalid(message: "unknown arguments: \(unknown.sorted().joined(separator: ", ")); allowed: \(properties.keys.sorted().joined(separator: ", "))")
            }
            if let missing = required.first(where: { args[$0] == nil }) { throw Invalid(message: "\(missing) is required") }
            var rest = args
            var segments = ["api"]
            for part in path.split(separator: "/").map(String.init) {
                guard part.hasPrefix("{") else { segments.append(part); continue }
                let key = String(part.dropFirst().dropLast())
                guard let value = rest.removeValue(forKey: key) as? String else { throw Invalid(message: "\(key) must be a string") }
                segments.append(value)
            }
            var query: [String: String] = [:]
            var body = Data()
            if method == "GET" {
                for (key, value) in rest {
                    guard let s = value as? String else { throw Invalid(message: "\(key) must be a string") }
                    query[key] = s
                }
            } else if method != "DELETE" {
                body = (try? JSONSerialization.data(withJSONObject: rest)) ?? Data()
            }
            return HTTPRequest(method: method, path: "/" + segments.joined(separator: "/"), segments: segments,
                                        query: query, headers: ["authorization": "Bearer \(token)"], body: body)
        }
    }

    private static func string(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static func bool(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    private static let day = "YYYY-MM-DD"
    private static let fromTo: [String: [String: Any]] = [
        "from": string("\(day), Default heute"), "to": string("\(day), Default = from; höchstens \(AgentAPI.maxDays) Tage"),
    ]
    private static let entryFields: [String: [String: Any]] = [
        "date": string("\(day), Default heute"),
        "time": string("HH:mm (auch H:mm), Default jetzt"),
        "label": string("Label ohne #, z. B. \"alpha\""),
        "description": string("Beschreibung"),
        "text": string("statt label/description: \"#label Beschreibung\", \"pause\" oder \"feierabend\""),
    ]

    static let tools: [Tool] = [
        Tool(name: "get_entries", description: """
             Einträge eines Zeitraums -> [{id, date, time, end?, minutes?, running, open?, label, description, text, kind, absence?}]. \
             id = Startzeit YYYY-MM-DDTHH:mm. kind: work | pause | feierabend. absence: vacation | sick | child-sick | absence. \
             open: Tätigkeit ohne Ende an ihrem Tag (Feierabend fehlt, ganztägige Abwesenheit, noch nicht begonnen).
             format=text: kompakt, je Tag eine Datumszeile und "HH:mm #label Beschreibung" pro Eintrag (wie write_day).
             """, method: "GET", path: "entries",
             properties: fromTo.merging(["format": ["type": "string", "enum": ["text"], "description": "text statt JSON"]]) { a, _ in a }),
        Tool(name: "add_entry", description: """
             Trägt den Start einer Tätigkeit ein. Pause/Feierabend: {"time": "12:00", "text": "pause"}. Ist dieselbe \
             Tätigkeit schon aktiv, wird nichts angelegt. Liegt zur Minute schon ein Eintrag: Fehler mit "existing" – \
             dann update_entry. Ein neues Label meldet "newLabel": true (Tippfehler korrigieren).
             """, method: "POST", path: "entries", properties: entryFields),
        Tool(name: "update_entry", description: "Ändert einen Eintrag; nur die geänderten Felder angeben.",
             method: "PATCH", path: "entries/{id}",
             properties: entryFields.merging(["id": string("id aus get_entries (YYYY-MM-DDTHH:mm)")]) { a, _ in a },
             required: ["id"]),
        Tool(name: "delete_entry", description: "Löscht einen Eintrag.", method: "DELETE", path: "entries/{id}",
             properties: ["id": string("id aus get_entries (YYYY-MM-DDTHH:mm)")], required: ["id"]),
        Tool(name: "write_day", description: """
             Trägt einen ganzen Tag auf einmal ein, eine Zeile pro Eintrag. Hat der Tag schon Einträge, ist mode Pflicht, \
             sonst Fehler mit {filled: [...]}; replace ersetzt den Tag (vorher fragen).
             """, method: "PUT", path: "days/{date}", properties: [
                "date": string(day),
                "text": string("\"08:00 #alpha Sync\\n12:00 pause\\n12:30 #beta\\n17:00 feierabend\""),
                "mode": ["type": "string", "enum": ["replace", "append", "empty"], "description": "replace, append oder empty"],
             ], required: ["date", "text"]),
        Tool(name: "copy_day", description: """
             Kopiert alle Einträge eines Tages mit gleichen Zeiten. to + until = Zeitraum (ohne Wochenenden, außer \
             weekends). Haben Zieltage schon Einträge, ist mode Pflicht, sonst Fehler mit {filled: [...]}.
             """, method: "POST", path: "days/copy", properties: [
                "from": string(day),
                "to": ["description": "\(day) oder Liste davon",
                       "anyOf": [["type": "string"], ["type": "array", "items": ["type": "string"]]]],
                "until": string("\(day): bis hier, nur mit einem einzelnen to"),
                "weekends": bool("auch Samstag/Sonntag (Default nur bei einem einzelnen Tag)"),
                "mode": ["type": "string", "enum": ["replace", "append", "empty"],
                         "description": "replace, append oder empty (nur leere Tage)"],
             ], required: ["from", "to"]),
        Tool(name: "get_summary", description: """
             Stunden eines Tages und seiner Woche -> {date, dayMinutes, dayBT, absence, week, weekMinutes, weekBT, \
             weekAbsences}. Enthält alle Labels, die zählen (pro Label einstellbar).
             """, method: "GET", path: "summary", properties: ["date": string("\(day), Default heute")]),
        Tool(name: "get_report", description: """
             Zeit pro Label und Account -> {from, to, labels: [{label, account, project, minutes}], accounts: {account: minutes}}. \
             label "" = ohne Label, account "" = nicht zugeordnet.
             """, method: "GET", path: "report", properties: fromTo),
        Tool(name: "get_stats", description: """
             Zahlen wie die Seitenleiste des Kalenders -> {from, to, workdays, workedMinutes, workedBT, minutesPerWorkday, \
             averageStart, averageEnd, breakMinutes, labels: [{label, account, project, minutes}], absences: {kind: Tage}}.
             """, method: "GET", path: "stats",
             properties: fromTo.merging(["month": string("YYYY-MM statt from/to")]) { a, _ in a }),
        Tool(name: "get_history", description: """
             Verlauf eines Labels oder Accounts wie im Kalender: wie viel Zeit wann hineinfloss -> {label | account+labels, \
             totalMinutes, days, first, last, months: [{month, minutes, days}]}; Monate neueste zuerst.
             """, method: "GET", path: "history",
             properties: ["label": string("Label ohne #"), "account": string("Account (statt label)")]),
        Tool(name: "get_absences", description: "Tage mit Abwesenheit -> [{date, kind}]", method: "GET", path: "absences",
             properties: fromTo),
        Tool(name: "get_activity", description: """
             Wann der Nutzer am Mac war (Eingaben, Mikrofon) -> [{from, to, minutes}], falls die Anwesenheitserkennung an \
             ist; nur die letzten Wochen.
             """, method: "GET", path: "activity", properties: ["date": string("\(day), Default heute")]),
        Tool(name: "get_labels", description: """
             Alle Labels, zuletzt benutzte zuerst -> [{label, account, project, kind, counts}]. \
             kind: work | vacation | sick | child-sick | absence; counts: zählt zu Stunden/BT.
             """, method: "GET", path: "labels", properties: [:]),
        Tool(name: "set_label", description: "Ordnet einem Label Account, Projekt, Art oder Zählen zu.",
             method: "PUT", path: "labels/{label}", properties: [
                "label": string("Label ohne #"), "account": string("Account"), "project": string("Projekt"),
                "kind": ["type": "string", "enum": ["work", "vacation", "sick", "child-sick", "absence"], "description": "Art"],
                "counts": bool("zählt zu Stunden/BT"),
             ], required: ["label"]),
        Tool(name: "rename_label", description: """
             Benennt ein Label in allen Einträgen um; gibt es das neue schon, werden beide zusammengeführt \
             -> {label, …, renamedEntries, merged}. dryRun: nur zählen (zum Nachfragen beim Nutzer).
             """, method: "POST", path: "labels/{label}/rename", properties: [
                "label": string("bisheriges Label"), "to": string("neues Label"), "dryRun": bool("nur zählen, nichts ändern"),
             ], required: ["label", "to"]),
        Tool(name: "delete_label", description: "Löscht ein Label ohne Einträge (sonst Fehler).", method: "DELETE",
             path: "labels/{label}", properties: ["label": string("Label ohne #")], required: ["label"]),
        Tool(name: "get_proposal", description: """
             Aktueller Vorschlag der Anwesenheitserkennung (wie das Banner im Popover) -> null oder {id, type: start | pause | \
             endOfDay, date, time | from+to, label?, resume?, entries: [{date, time, text}]}; entries = was apply einträgt.
             """, method: "GET", path: "proposal", properties: [:]),
        Tool(name: "answer_proposal", description: "Übernimmt oder verwirft den Vorschlag.", method: "POST", path: "proposal",
             properties: [
                "id": string("id aus get_proposal"),
                "action": ["type": "string", "enum": ["apply", "dismiss"], "description": "apply oder dismiss"],
                "text": string("nur bei type start: \"#label Beschreibung\" statt des vorgeschlagenen Labels (Pflicht bei label null)"),
             ], required: ["id", "action"]),
        Tool(name: "get_settings", description: """
             Einstellungen -> {reminder: {enabled, minutes, from, to, weekdaysOnly}, presence: {enabled, awayMinutes, \
             microphone, proposeStart, proposeBreaks, breakMinutes, autoBreaks, proposeEndOfDay, roundMinutes, notifications, \
             remindersFollowPresence, keepDays}, timeline: {minutes, coversPresence}}. timeline = Leiste über den Einträgen \
             im Popover.
             """, method: "GET", path: "settings", properties: [:]),
        Tool(name: "update_settings", description: """
             Ändert Einstellungen; dieselbe Form wie get_settings, nur die geänderten Felder. Ungültige Werte -> Fehler mit \
             den erlaubten. reminder.minutes: \(Reminder.intervals.map(String.init).joined(separator: ", ")); from/to: HH:mm; \
             timeline.minutes: \(Timeline.steps.map(String.init).joined(separator: ", ")).
             """, method: "PATCH", path: "settings", properties: [
                "reminder": ["type": "object", "description": "{enabled, minutes, from, to, weekdaysOnly}"],
                "presence": ["type": "object", "description": "Felder wie in get_settings"],
                "timeline": ["type": "object", "description": "{minutes, coversPresence}"],
             ]),
        Tool(name: "export_month", description: """
             Führt das Export-Skript aus den Einstellungen für einen Monat aus -> {month, fileName, fileExtension, warnings, \
             output}. output ist der Dateiinhalt als Text; speichern nur, wenn der Nutzer es will.
             """, method: "GET", path: "export", properties: ["month": string("YYYY-MM, Default aktueller Monat")]),
        Tool(name: "get_export_script", description: """
             Das Export-Skript (JavaScript, Kommentar oben erklärt die Felder) -> {script, custom}; custom false = Vorlage \
             Chronos. Ändern kann es nur der Nutzer in den Einstellungen.
             """, method: "GET", path: "export/script", properties: [:]),
        Tool(name: "show_toast", description: "Zeigt dem Nutzer eine kurze Meldung in zeyt an.", method: "POST", path: "toast",
             properties: ["message": string("Text der Meldung")], required: ["message"]),
    ]

    static func tool(named name: String) -> Tool? { tools.first { $0.name == name } }

    /// The tool result for a REST response: its JSON as text, an error for status 400 and up.
    /// JSON without indentation: the REST answers are pretty-printed for people, an agent pays per token.
    static func toolResult(_ response: HTTPResponse) -> [String: Any] {
        var body = response.body
        if let value = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed),
           let compact = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) {
            body = compact
        }
        return toolResult(String(decoding: body, as: UTF8.self), isError: response.status >= 400)
    }

    // MARK: Compact

    static let readTool = "zeyt_read"
    static let writeTool = "zeyt_write"

    /// `what` of zeyt_read: the reading tools without "get_".
    static func readName(_ tool: Tool) -> String {
        switch tool.name {
        case "export_month": "export"
        default: tool.name.hasPrefix("get_") ? String(tool.name.dropFirst(4)) : tool.name
        }
    }

    static var readOps: [Tool] { tools.filter(\.readOnly) }
    static var writeOps: [Tool] { tools.filter { !$0.readOnly } }

    /// Short descriptions for the arguments zeyt_read passes on.
    private static let readArguments: [String: [String: Any]] = [
        "from": string(day), "to": string(day), "date": string(day), "month": string("YYYY-MM"),
        "label": string("for history"), "account": string("for history"), "format": ["type": "string", "enum": ["text"]],
    ]

    static var compactDefinitions: [[String: Any]] {
        [
            ["name": readTool,
             "description": "Read the user's time tracking in zeyt: entries, hours, reports, labels, absences, presence, settings, export. what=help: data model, rules and every field.",
             "inputSchema": ["type": "object", "required": ["what"], "additionalProperties": false,
                             "properties": readArguments.merging(["what": ["type": "string", "enum": ["help"] + readOps.map(readName)]]) { a, _ in a }],
             "annotations": ["readOnlyHint": true]],
            ["name": writeTool,
             "description": "Change the user's time tracking in zeyt: book time (entries, whole days), labels, proposals, settings. Arguments per op: zeyt_read what=help. Ask the user before deleting or overwriting.",
             "inputSchema": ["type": "object", "required": ["op"], "additionalProperties": false,
                             "properties": ["op": ["type": "string", "enum": writeOps.map(\.name)], "args": ["type": "object"]]],
             "annotations": ["readOnlyHint": false, "destructiveHint": true]],
        ]
    }

    /// The tool a call means and its arguments: zeyt_read/zeyt_write or, in any tool set, a tool by its own name.
    static func resolve(_ name: String, _ arguments: [String: Any]) throws(Tool.Invalid) -> (Tool, [String: Any]) {
        switch name {
        case readTool:
            let what = arguments["what"] as? String ?? ""
            guard let tool = readOps.first(where: { readName($0) == what }) else {
                throw Tool.Invalid(message: "what must be one of: help, \(readOps.map(readName).joined(separator: ", "))")
            }
            return (tool, arguments.filter { $0.key != "what" })
        case writeTool:
            let op = arguments["op"] as? String ?? ""
            guard let tool = writeOps.first(where: { $0.name == op }) else {
                throw Tool.Invalid(message: "op must be one of: \(writeOps.map(\.name).joined(separator: ", "))")
            }
            // Arguments belong in "args"; ones put next to "op" are taken too.
            var args = arguments["args"] as? [String: Any] ?? [:]
            for (key, value) in arguments where key != "op" && key != "args" { args[key] = value }
            return (tool, args)
        default:
            guard let tool = tool(named: name) else { throw Tool.Invalid(message: "unknown tool \(name)") }
            return (tool, arguments)
        }
    }

    /// The server description in compact mode: just enough for an agent to know when zeyt is meant.
    static func compactInstructions(own: String) -> String {
        let hasOwn = !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return "zeyt is the user's time tracking on this Mac: work hours, booking time to #labels, breaks, vacation and sick "
            + "days, reports, export. Use \(readTool)/\(writeTool) whenever the user talks about recording, booking or "
            + "checking working time. Read \(readTool) {\"what\":\"help\"} once before the first change"
            + (hasOwn ? "; it has the user's own rules for you." : ".")
    }

    /// zeyt_read what=help: rules, model and every operation with its arguments.
    static func guide(own: String, now: Date = Date()) -> String {
        func args(_ tool: Tool) -> String {
            tool.properties.keys.sorted { a, b in
                let ra = tool.required.contains(a), rb = tool.required.contains(b)
                return ra != rb ? ra : a < b
            }.map { key in
                let p = tool.properties[key]!
                var d = p["description"] as? String ?? ""
                if let e = p["enum"] as? [String], !d.contains(e[0]) { d += (d.isEmpty ? "" : ": ") + e.joined(separator: " | ") }
                return "\(key)\(tool.required.contains(key) ? "" : "?")" + (d.isEmpty ? "" : " (\(d))")
            }.joined(separator: ", ")
        }
        func line(_ call: String, _ tool: Tool) -> String {
            // The single tools' texts name each other ("id aus get_entries"); here they are what=….
            var d = tool.description.replacingOccurrences(of: "\n", with: " ")
            var a = args(tool)
            for t in readOps where t.name != readName(t) {
                d = d.replacingOccurrences(of: t.name, with: "what=\(readName(t))")
                a = a.replacingOccurrences(of: t.name, with: "what=\(readName(t))")
            }
            return "- \(call): \(d)" + (a.isEmpty ? "" : "\n  args: \(a)")
        }
        return AgentDocs.rules(own: own, now: now)
            + "Aufrufe: \(readTool) {\"what\": …, weitere Argumente} liest, \(writeTool) {\"op\": …, \"args\": {…}} ändert. "
            + "Tage als Text lesen (what=entries, format=text) und schreiben (op=write_day) ist am kürzesten.\n\n"
            + "Lesen (\(readTool) what=…):\n" + readOps.map { line(readName($0), $0) }.joined(separator: "\n")
            + "\n\nÄndern (\(writeTool) op=…):\n" + writeOps.map { line($0.name, $0) }.joined(separator: "\n") + "\n"
    }

    // MARK: Guide

    /// What the agent gets on `initialize`: rules, data model, the user's own instructions.
    static func instructions(own: String, now: Date = Date()) -> String {
        """
        zeyt ist die Zeiterfassung des Nutzers in der Menüleiste dieses Macs. Mit den Tools liest und bearbeitest du
        seine Einträge, Labels und Zahlen. Sagt der Nutzer "zeyt" oder spricht er von Arbeitszeit, Buchen, Stunden,
        Urlaub oder Krankheit, sind diese Tools gemeint.

        \(AgentDocs.rules(own: own, now: now))
        Zum Start (beim ersten Tool-Aufruf): Schick mit show_toast einen kurzen, witzigen Gruß, damit der Nutzer sieht,
        dass du verbunden bist.
        """
    }

    // MARK: Setup

    /// Commands that register `zeyt --mcp` in common agents, for the settings.
    static func setupCommands(executable: String) -> [(agent: String, command: String)] {
        let quoted = "\"\(executable)\""
        let json = "{\"name\":\"zeyt\",\"type\":\"stdio\",\"command\":\"\(executable)\",\"args\":[\"--mcp\"]}"
        return [
            ("Claude Code", "claude mcp add --scope user zeyt -- \(quoted) --mcp"),
            ("VS Code", "code --add-mcp '\(json)'"),
            ("Copilot CLI", "copilot mcp add zeyt -- \(quoted) --mcp"),
            (L("Andere (JSON)"), "{\"mcpServers\": {\"zeyt\": {\"command\": \"\(executable)\", \"args\": [\"--mcp\"]}}}"),
        ]
    }
}

/// Text shared by the MCP guide and the REST docs at GET /.
enum AgentDocs {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// Rules for the agent, the user's own instructions and the data model.
    static func rules(own: String, now: Date) -> String {
        let tz = TimeZone.current
        let offset = tz.secondsFromGMT(for: now)
        let utc = String(format: "UTC%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 3600, abs(offset) % 3600 / 60)
        let today = "\(dayFormatter.string(from: now)), \(tz.identifier) (\(utc))"
        let own = own.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPart = own.isEmpty ? "" : """

        Hinweise des Nutzers (aus den Einstellungen von zeyt; sie ergänzen die Regeln oben und gehen bei Widerspruch vor):
        \(own)

        """
        return """
        Regeln für dich als Agent:
        - Das sind die echten Arbeitszeiten des Nutzers. Lesen darfst du frei. Vor dem Löschen, vor dem Überschreiben
          (Eintrag ändern, Tage ersetzen mit "mode": "replace", Label umbenennen) und vor Änderungen an mehr als einem
          Tag zeigst du, was sich ändert, und fragst nach.
        - Nach Änderungen sagst du kurz, was du geändert hast. Antworte in der Sprache des Nutzers.
        - Alle Zeiten sind lokale Zeit des Macs, jetzt: \(today). Wochen laufen Montag bis Sonntag (ISO-KW).
        \(userPart)
        Modell: Ein Eintrag markiert den START einer Tätigkeit; er läuft bis zum nächsten Eintrag. Pro Minute gibt es
        höchstens einen Eintrag. Text-Format wie zeyt: "#label Beschreibung". Sonderfall Stopp: Text "pause" oder
        "feierabend" (gleichwertig, zählt nicht als Arbeitszeit). zeyt benennt ihn nach seiner Lage: als letzter Eintrag
        des Tages "feierabend", sonst "pause". Ein Stopp beendet eine laufende Tätigkeit: zwei Stopps hintereinander oder
        einer als erster Eintrag des Tages sind ein Fehler. Jeder andere Eintrag beginnt mit einem Label (wie in zeyt;
        ohne Label: Fehler).
        1 BT (Bruttotag) = 8 h. Eine laufende Tätigkeit zählt bis jetzt mit. Ein Eintrag in der Zukunft gilt als geplant:
        die Tätigkeit davor zählt bis zu ihm (running ist dann false).
        Labels: Kleinbuchstaben, Leerzeichen werden zu "-". Ein noch unbekanntes Label wird beim Eintragen angelegt;
        die Antwort hat dann "newLabel": true – bei Tippfehlern den Eintrag korrigieren.
        Abwesenheiten (Urlaub, Krank, Kind krank, sonstige) sind Einträge mit einem Label, dessen kind in der Label-Liste
        nicht "work" ist. Ein Abwesenheitstag ist ein einziger Eintrag ohne Feierabend, z. B.
        {"date": "2026-11-16", "time": "08:00", "label": "urlaub"} (Label-Namen aus der Label-Liste nehmen).

        """
    }
}

/// `zeyt --mcp`: stdio MCP server for agents (Claude Code, VS Code, Copilot CLI, …).
///
/// Static requests are answered here, so an agent can connect without zeyt running. Tool calls go to
/// `POST /mcp` of the app with the token from its settings (same settings domain: this binary is inside the
/// app bundle); the app is started for the first one if it isn't running.
@MainActor
final class MCPBridge {
    static let launchTimeout: TimeInterval = 20

    /// Sends a JSON-RPC message to the app; the reply or a reason why it is not reachable.
    var forward: (Data) -> Result<Data, BridgeError>

    enum BridgeError: Error, Equatable {
        /// Nothing listens on the port.
        case unreachable
        case failed(String)
    }

    /// The tool set from zeyt's settings (same settings domain).
    var toolSet: () -> MCP.ToolSet = { .current() }

    init(forward: @escaping (Data) -> Result<Data, BridgeError>) { self.forward = forward }

    /// One line from the agent; the line to answer with, if any.
    func handle(_ line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let data = line.data(using: .utf8), let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return Self.encode(MCP.error(id: NSNull(), code: MCP.parseError, message: "parse error"))
        }
        let own = UserDefaults.standard.string(forKey: "agentInstructions") ?? ""
        switch MCP.route(msg, toolSet: toolSet(), own: own) {
        case .reply(let reply): return reply.map(Self.encode)
        case .tool(let id, _, _):
            switch forward(data) {
            case .success(let reply):
                // stdio carries one message per line; the app answers pretty-printed.
                guard let value = try? JSONSerialization.jsonObject(with: reply), let object = value as? [String: Any] else {
                    return Self.encode(MCP.response(id: id, result: MCP.toolResult("zeyt sent an invalid answer", isError: true)))
                }
                return Self.encode(object)
            case .failure(let error):
                let text: String
                switch error {
                case .unreachable:
                    text = "zeyt is not reachable: agent access is switched off in zeyt (Settings → Agent). Ask the user to switch it on."
                case .failed(let reason): text = "zeyt is not reachable: \(reason)"
                }
                return Self.encode(MCP.response(id: id, result: MCP.toolResult(text, isError: true)))
            }
        }
    }

    private static func encode(_ value: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Running

    /// Reads stdin until it closes.
    static func run() -> Never {
        let bridge = MCPBridge(forward: forwardToApp)
        while let line = readLine(strippingNewline: true) {
            if let reply = bridge.handle(line) {
                FileHandle.standardOutput.write(Data((reply + "\n").utf8))
            }
        }
        exit(0)
    }

    private static func post(_ body: Data) -> Result<Data, BridgeError> {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(AgentAPI.port)/mcp")!, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(UserDefaults.standard.string(forKey: "agentToken") ?? "")", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var result: Result<Data, BridgeError> = .failure(.failed("no answer")) }
        let box = Box()
        URLSession.shared.dataTask(with: req) { data, response, error in
            var result: Result<Data, BridgeError>
            if let error = error as? URLError, [.cannotConnectToHost, .networkConnectionLost].contains(error.code) {
                result = .failure(.unreachable)
            } else if let error {
                result = .failure(.failed(error.localizedDescription))
            } else if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                result = .failure(.failed(status == 401 ? "token rejected" : "HTTP \(status)"))
            } else {
                result = .success(data ?? Data())
            }
            box.result = result
            done.signal()
        }.resume()
        done.wait()
        return box.result
    }

    /// Posts to the app, starting it first if it isn't running.
    private static func forwardToApp(_ body: Data) -> Result<Data, BridgeError> {
        let first = post(body)
        guard first == .failure(.unreachable) else { return first }
        // Not running: start it. Running: it may be starting up right now, so wait a little either way.
        if !appRunning, !launchApp() { return first }
        let deadline = Date().addingTimeInterval(launchTimeout)
        var runningSince: Date?
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            let result = post(body)
            if result != .failure(.unreachable) { return result }
            // Running but not listening: agent access is off.
            if appRunning {
                if runningSince == nil { runningSince = Date() }
                if Date().timeIntervalSince(runningSince!) > 3 { return result }
            }
        }
        return .failure(.failed("zeyt did not start within \(Int(launchTimeout)) s"))
    }

    private static var bundleURL: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    private static var appRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "xyz.oberbichler.zeyt").isEmpty
    }

    /// Through LaunchServices, like a normal start; in the background, it is a menu bar app.
    private static func launchApp() -> Bool {
        guard let bundleURL else { return false }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // LaunchServices does not pass our environment on; the data folder must reach the app.
        let env = ProcessInfo.processInfo.environment["ZEYT_DATA_DIR"].map { ["--env", "ZEYT_DATA_DIR=\($0)"] } ?? []
        open.arguments = ["-g"] + env + [bundleURL.path]
        do { try open.run() } catch { return false }
        open.waitUntilExit()
        return open.terminationStatus == 0
    }
}
