import Foundation
import Testing
@testable import zeyt

/// MCP through the app's `POST /mcp` and the stdio bridge (`zeyt --mcp`), without a server.
/// Days for the tests ("YYYY-MM-DD", local time).
enum AgentAPITestsDay {
    static func parse(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }
}

@MainActor
@Suite(.serialized) final class MCPTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-mcp-\(UUID().uuidString)")
    let suite = "zeyt-mcp-tests-\(UUID().uuidString)"
    let store: EntryStore
    let api: AgentAPI
    let state = AppState()

    init() {
        store = EntryStore(directory: dir)
        api = AgentAPI(store: store, defaults: UserDefaults(suiteName: suite)!)
        api.state = state
        // Most tests call the single tools; the compact set has its own tests.
        useToolSet(.full)
    }

    func useToolSet(_ set: MCP.ToolSet) { UserDefaults(suiteName: suite)!.set(set.rawValue, forKey: MCP.ToolSet.key) }

    deinit {
        try? FileManager.default.removeItem(at: dir)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// Posts raw JSON to /mcp; status and the parsed reply.
    func post(_ body: Data, token: String? = nil) -> (Int, Any?) {
        let head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(token ?? api.token)\r\nContent-Length: \(body.count)\r\n\r\n"
        let res = api.handle(HTTPRequest.parse(Data(head.utf8) + body)!)
        return (res.status, try? JSONSerialization.jsonObject(with: res.body))
    }

    func rpc(_ method: String, _ params: [String: Any] = [:], id: Int = 1) -> [String: Any] {
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        return post(try! JSONSerialization.data(withJSONObject: msg)).1 as? [String: Any] ?? [:]
    }

    /// Calls a tool; its text and whether it is an error.
    func tool(_ name: String, _ arguments: [String: Any] = [:]) -> (text: String, isError: Bool) {
        let result = rpc("tools/call", ["name": name, "arguments": arguments])["result"] as? [String: Any] ?? [:]
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        return (text, result["isError"] as? Bool ?? false)
    }

    func json(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) }

    @Test func initializeNegotiatesAndCarriesInstructions() {
        api.instructions = "Meetings auf #intern buchen."
        let r = rpc("initialize", ["protocolVersion": "2025-03-26", "clientInfo": ["name": "test"]])["result"] as! [String: Any]
        #expect(r["protocolVersion"] as? String == "2025-03-26")
        let text = r["instructions"] as! String
        #expect(text.contains("Regeln für dich als Agent") && text.contains("Meetings auf #intern buchen."))
        #expect(text.contains("show_toast"))
        let old = rpc("initialize", ["protocolVersion": "1999-01-01"])["result"] as! [String: Any]
        #expect(old["protocolVersion"] as? String == MCP.fallbackVersion)
    }

    @Test func listsToolsWithSchemas() {
        let tools = (rpc("tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
        #expect(tools.count == MCP.tools.count)
        #expect(Set(tools.compactMap { $0["name"] as? String }).count == tools.count, "names are unique")
        for t in tools {
            #expect((t["inputSchema"] as? [String: Any])?["type"] as? String == "object", "\(t["name"]!)")
            #expect(!(t["description"] as? String ?? "").isEmpty)
        }
    }

    /// Every tool reaches an endpoint the REST handler knows.
    @Test func everyToolHasAnEndpoint() throws {
        for t in MCP.tools {
            var args: [String: Any] = [:]
            for key in t.required { args[key] = key == "to" && t.name == "copy_day" ? "2026-11-10" : "x" }
            let request = try t.request(args, token: api.token)
            let text = String(decoding: api.handle(request).body, as: UTF8.self)
            #expect(!text.contains("unknown endpoint") && !text.contains("use "), "\(t.name): \(text)")
        }
    }

    @Test func toolsReadAndWriteEntries() {
        let added = tool("add_entry", ["date": "2026-11-09", "time": "08:00", "label": "alpha", "description": "Sync"])
        #expect(!added.isError)
        #expect((json(added.text) as? [String: Any])?["newLabel"] as? Bool == true)
        let entries = json(tool("get_entries", ["from": "2026-11-09"]).text) as? [[String: Any]] ?? []
        #expect(entries.map { $0["text"] as? String } == ["#alpha Sync"])
        #expect(!tool("update_entry", ["id": "2026-11-09T08:00", "time": "08:30"]).isError)
        #expect(store.entries.first?.text == "#alpha Sync")
        #expect(!tool("rename_label", ["label": "alpha", "to": "beta"]).isError)
        #expect(store.entries.first?.text == "#beta Sync")
        #expect(!tool("delete_entry", ["id": "2026-11-09T08:30"]).isError)
        #expect(store.entries.isEmpty)
    }

    @Test func errorsAreToolResults() {
        #expect(tool("delete_entry", ["id": "2026-11-09T08:00"]).isError)
        let unknown = tool("get_entries", ["day": "2026-11-09"])
        #expect(unknown.isError && unknown.text.contains("unknown arguments: day"))
        #expect(tool("get_entries", ["from": 5]).isError)
        #expect(tool("delete_entry").text == "id is required")
        #expect(tool("nope").isError)
        #expect(tool("add_entry", ["time": "25:00", "label": "x"]).isError)
        #expect(store.entries.isEmpty)
    }

    @Test func protocolDetails() {
        let note = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(post(note).0 == 202)
        #expect((rpc("frobnicate")["error"] as? [String: Any])?["code"] as? Int == MCP.methodNotFound)
        #expect(post(Data("{not json".utf8)).0 == 200)
        #expect(post(Data("{}".utf8), token: "wrong").0 == 401)
        // A batch answers each request, not the notification.
        let batch = try! JSONSerialization.data(withJSONObject: [
            ["jsonrpc": "2.0", "id": 1, "method": "ping"],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "get_labels"]],
        ])
        #expect((post(batch).1 as? [[String: Any]])?.compactMap { $0["id"] as? Int } == [1, 2])
    }

    // MARK: Bridge

    @Test func bridgeAnswersStaticRequestsItself() {
        var forwarded = 0
        let bridge = MCPBridge { _ in forwarded += 1; return .failure(.unreachable) }
        bridge.toolSet = { .full }
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let reply = json(bridge.handle(line)!) as! [String: Any]
        #expect(((reply["result"] as? [String: Any])?["tools"] as? [Any])?.count == MCP.tools.count)
        #expect(bridge.handle(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}"#)!.contains("instructions"))
        #expect(bridge.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(bridge.handle("") == nil)
        #expect(bridge.handle("{oops")!.contains("\(MCP.parseError)"))
        #expect(bridge.handle(#"{"jsonrpc":"2.0","id":3,"method":"logging/setLevel","params":{}}"#)!.contains("\(MCP.methodNotFound)"))
        #expect(forwarded == 0, "only tool calls need the app")
    }

    @Test func bridgeForwardsToolCallsToTheApp() {
        let bridge = MCPBridge { [self] body in
            let head = "POST /mcp HTTP/1.1\r\nAuthorization: Bearer \(api.token)\r\nContent-Length: \(body.count)\r\n\r\n"
            return .success(api.handle(HTTPRequest.parse(Data(head.utf8) + body)!).body)
        }
        let line = ##"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"add_entry","arguments":{"date":"2026-11-09","time":"09:00","text":"#alpha"}}}"##
        let answer = bridge.handle(line)!
        #expect(!answer.contains("\n"), "one message per line")
        let reply = json(answer) as! [String: Any]
        #expect(reply["id"] as? Int == 7)
        #expect(store.entries.map(\.text) == ["#alpha"])

        let off = MCPBridge { _ in .failure(.unreachable) }
        let r = json(off.handle(line)!) as! [String: Any]
        let result = r["result"] as! [String: Any]
        #expect(result["isError"] as? Bool == true)
        #expect(((result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "").contains("Settings → Agent"))
    }

    // MARK: Compact

    @Test func compactIsTheDefaultAndSmall() {
        UserDefaults(suiteName: suite)!.removeObject(forKey: MCP.ToolSet.key)
        #expect(MCP.ToolSet.current(UserDefaults(suiteName: suite)!) == .compact)
        let r = rpc("initialize", ["protocolVersion": "2025-06-18"])["result"] as! [String: Any]
        let instructions = r["instructions"] as! String
        #expect(instructions.contains("zeyt_read") && instructions.count < 500)
        #expect(!instructions.contains("own rules"))
        api.instructions = "Meetings auf #intern."
        #expect((rpc("initialize")["result"] as! [String: Any])["instructions"].map { "\($0)" }!.contains("own rules"))
        let tools = (rpc("tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
        #expect(tools.compactMap { $0["name"] as? String } == ["zeyt_read", "zeyt_write"])
        // What an agent loads up front, in characters (about 4 per token).
        let upFront = try! JSONSerialization.data(withJSONObject: tools).count + instructions.count
        #expect(upFront < 2500, "\(upFront)")
    }

    @Test func compactCoversEveryTool() {
        useToolSet(.compact)
        let read = Set(MCP.readOps.map(MCP.readName)), write = Set(MCP.writeOps.map(\.name))
        #expect(read.count + write.count == MCP.tools.count)
        let help = tool("zeyt_read", ["what": "help"])
        #expect(!help.isError && help.text.contains("Regeln für dich als Agent"))
        for t in MCP.tools { #expect(help.text.contains("- \(t.readOnly ? MCP.readName(t) : t.name):"), "\(t.name)") }
    }

    @Test func compactReadsAndWrites() {
        useToolSet(.compact)
        // Arguments in "args" or next to "op".
        #expect(!tool("zeyt_write", ["op": "add_entry", "args": ["date": "2026-11-09", "time": "08:00", "text": "#alpha Sync"]]).isError)
        #expect(!tool("zeyt_write", ["op": "add_entry", "date": "2026-11-09", "time": "12:00", "text": "pause"]).isError)
        let text = tool("zeyt_read", ["what": "entries", "from": "2026-11-09", "format": "text"])
        #expect(text.text == "2026-11-09\n08:00 #alpha Sync\n12:00 feierabend")
        // JSON answers without indentation.
        #expect(!tool("zeyt_read", ["what": "summary", "date": "2026-11-09"]).text.contains("\n"))
        #expect(tool("zeyt_read", ["what": "nope"]).text.contains("what must be one of: help, entries"))
        #expect(tool("zeyt_write", ["op": "get_entries"]).isError)
        #expect(tool("zeyt_read", ["what": "labels", "op": "x"]).text.contains("unknown arguments: op"))
        // The single tools still work.
        #expect(!tool("get_labels").isError)
    }

    @Test func writeDayAndHistory() {
        let day = "08:00 #alpha Sync\n12:00 pause\n12:30 #beta\n17:00 feierabend"
        #expect(!tool("write_day", ["date": "2026-11-09", "text": day]).isError)
        #expect(store.entries.map(\.text) == ["#alpha Sync", "pause", "#beta", "feierabend"])
        // Filled: mode needed; replace takes the new day.
        let again = tool("write_day", ["date": "2026-11-09", "text": "09:00 #gamma"])
        #expect(again.isError && again.text.contains("filled"))
        #expect(!tool("write_day", ["date": "2026-11-09", "text": "09:00 #gamma\n10:00 feierabend", "mode": "replace"]).isError)
        #expect(store.entries.map(\.text) == ["#gamma", "feierabend"])
        // Every line needs a label; nothing is written otherwise.
        let bad = tool("write_day", ["date": "2026-11-10", "text": "08:00 #alpha\n09:00 Daily"])
        #expect(bad.isError && bad.text.contains("09:00 Daily"))
        #expect(tool("write_day", ["date": "2026-11-10", "text": "8-12 alpha"]).isError)
        #expect(tool("write_day", ["date": "2026-11-10", "text": "08:00 #a\n8:00 #b"]).isError)
        #expect(store.entries(on: AgentAPITestsDay.parse("2026-11-10")).isEmpty)

        let h = json(tool("get_history", ["label": "gamma"]).text) as? [String: Any] ?? [:]
        #expect(h["totalMinutes"] as? Int == 60 && h["days"] as? Int == 1)
        #expect((h["months"] as? [[String: Any]])?.first?["month"] as? String == "2026-11")
        #expect(tool("get_history").isError)
        #expect(tool("get_history", ["label": "nope"]).isError)
    }

    @Test func stopsNeedSomethingToEnd() {
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "07:00", "text": "feierabend"]).isError)
        #expect(!tool("add_entry", ["date": "2026-11-09", "time": "08:00", "text": "#alpha"]).isError)
        #expect(!tool("add_entry", ["date": "2026-11-09", "time": "17:00", "text": "feierabend"]).isError)
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "18:00", "text": "feierabend"]).isError)
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "18:00", "text": "pause"]).isError)
        #expect(tool("update_entry", ["id": "2026-11-09T08:00", "text": "pause"]).isError)
        let day = tool("write_day", ["date": "2026-11-10", "text": "08:00 #alpha\n12:00 pause\n13:00 feierabend"])
        #expect(day.isError && day.text.contains("13:00 feierabend"))
        #expect(store.entries(on: AgentAPITestsDay.parse("2026-11-10")).isEmpty)
        #expect(tool("write_day", ["date": "2026-11-09", "text": "19:00 pause", "mode": "append"]).isError)
        #expect(store.entries.map(\.text) == ["#alpha", "feierabend"])
    }

    @Test func everyEntryNeedsALabel() {
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "08:00", "description": "Daily"]).text.contains("needs a label"))
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "08:00", "text": "Daily"]).isError)
        #expect(tool("add_entry", ["date": "2026-11-09", "time": "08:00", "text": "# Daily"]).isError)
        #expect(!tool("add_entry", ["date": "2026-11-09", "time": "08:00", "text": "#alpha"]).isError)
        #expect(!tool("add_entry", ["date": "2026-11-09", "time": "12:00", "text": "pause"]).isError)
        #expect(tool("update_entry", ["id": "2026-11-09T08:00", "label": ""]).isError)
        #expect(!tool("update_entry", ["id": "2026-11-09T08:00", "description": "Sync"]).isError)
        #expect(store.entries.map(\.text) == ["#alpha Sync", "feierabend"])
    }

    @Test func setupCommandsUseTheExecutable() {
        let commands = MCP.setupCommands(executable: "/Applications/zeyt.app/Contents/MacOS/zeyt")
        #expect(commands.first?.command == #"claude mcp add --scope user zeyt -- "/Applications/zeyt.app/Contents/MacOS/zeyt" --mcp"#)
        for c in commands { #expect(c.command.contains("--mcp")) }
    }
}
