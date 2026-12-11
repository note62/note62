import Foundation

// Fake ACP-style agent: line-delimited JSON-RPC 2.0 over stdio.
// Methods: initialize, echo, probe {vault, homeFile}, shutdown.
setvbuf(stdout, nil, _IOLBF, 0)

func reply(_ id: Any, result: Any) {
    let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
    if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
        let text = String(data: data, encoding: .utf8)
    {
        print(text)
    }
}

while let line = readLine() {
    guard let data = line.data(using: .utf8),
        let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let method = msg["method"] as? String, let id = msg["id"]
    else { continue }
    let params = msg["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
        reply(id, result: ["protocolVersion": 1, "agentInfo": ["name": "n62-fake-agent", "pid": Int(getpid())]])
    case "echo":
        reply(id, result: params)
    case "probe":
        let items = Checks.all(vault: params["vault"] as? String, homeFile: params["homeFile"] as? String)
        reply(id, result: ["checks": items.map { ["name": $0.0, "result": $0.1] }])
    case "shutdown":
        reply(id, result: "bye")
        exit(0)
    default:
        reply(id, result: "unknown method")
    }
}
