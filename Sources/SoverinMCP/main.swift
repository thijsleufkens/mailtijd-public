import Foundation
import MailtijdKit

// soverin-mcp: MCP-server (stdio, JSON-RPC 2.0) die Claude toegang geeft tot Soverin-mail
// (IMAP/SMTP) en -agenda (CalDAV), met de code van Mailtijd.
//
//   soverin-mcp login   gegevens en wachtwoorden instellen (in een terminal)
//   soverin-mcp check   verbinding testen
//   soverin-mcp         de server (Claude start hem zelf)

setvbuf(stdout, nil, _IOLBF, 0)

func log(_ s: String) { FileHandle.standardError.write(Data(("soverin-mcp: " + s + "\n").utf8)) }

let args = CommandLine.arguments.dropFirst()
if args.first == "login" {
    do { try Login.run() } catch { print("Fout: \(error)"); exit(1) }
    exit(0)
}

guard let config = Config.load(), !config.email.isEmpty else {
    log("nog niet ingesteld: draai eerst `soverin-mcp login` in een terminal")
    if args.first == "check" { exit(1) }
    // Toch starten, zodat Claude een duidelijke fout ziet.
    await Server(tools: nil).run()
    exit(0)
}

let tools = Tools(config: config)

if args.first == "check" {
    do {
        let folders = try await tools.call("mail_list_folders", [:])
        print("Mail: \((folders["folders"] as? [Any])?.count ?? 0) mappen")
    } catch { print("Mail: FOUT \(error)") }
    do {
        let cals = try await tools.call("calendar_list_calendars", [:])
        print("Agenda: \((cals["calendars"] as? [Any])?.count ?? 0) agenda's")
    } catch { print("Agenda: FOUT \(error)") }
    exit(0)
}

await Server(tools: tools).run()

/// Leest JSON-RPC-berichten per regel van stdin en schrijft antwoorden naar stdout.
@MainActor
struct Server {
    let tools: Tools?

    func run() async {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty,
                  let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let reply = await handle(msg) { write(reply) }
        }
    }

    private func write(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private func handle(_ msg: [String: Any]) async -> [String: Any]? {
        let method = msg["method"] as? String ?? ""
        guard let id = msg["id"] else { return nil }   // notificaties: geen antwoord
        let params = msg["params"] as? [String: Any] ?? [:]
        func result(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        switch method {
        case "initialize":
            return result([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "soverin", "version": "0.1.0"],
                "instructions": Tools.instructions,
            ])
        case "ping":
            return result([:])
        case "tools/list":
            return result(["tools": Tools.definitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard let tools else {
                return result(Self.text(["error": "Soverin is nog niet ingesteld. Draai `soverin-mcp login` in een terminal."], isError: true))
            }
            do {
                return result(Self.text(try await tools.call(name, arguments), isError: false))
            } catch {
                log("\(name): \(error)")
                return result(Self.text(["error": String(describing: error)], isError: true))
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Onbekende methode: \(method)"]]
        }
    }

    static func text(_ obj: [String: Any], isError: Bool) -> [String: Any] {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": isError]
    }
}
