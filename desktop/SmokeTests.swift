import Foundation

func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw DesktopError.input("测试失败：\(message)") }
}

func request(_ id: String, tool: String = "Bash") -> Frame {
    ["type": "control_request", "request_id": id,
     "request": ["subtype": "can_use_tool", "tool_name": tool, "input": ["command": "pwd"]]]
}

func reply(_ effects: [SessionEffect]) -> Frame? {
    for case let .send(frame) in effects {
        if let response = frame["response"] as? Frame { return response["response"] as? Frame }
    }
    return nil
}

@main
struct SmokeTests {
    static func main() throws {
        let env = try Launch.environment(host: "me@mini.example",
                                         source: ["ANTHROPIC_API_KEY": "fixture", "SSH_AUTH_SOCK": "/tmp/agent"])
        try require(env["ANTHROPIC_API_KEY"] == nil && env["CLAUDETTE_FORWARD_CLAUDE_ENV"] == "false", "不转发密钥")
        try require(env["SSH_AUTH_SOCK"] == "/tmp/agent", "保留本机 SSH Agent")
        try require((try? Launch.environment(host: "-oProxyCommand", source: [:])) == nil, "拒绝不合法主机")
        let args = try Launch.args(doctor: false)
        try require(args.contains("--setting-sources=") && args.contains("--strict-mcp-config"), "不继承 Claude 配置和 MCP")
        try require(args.contains(where: { $0.hasPrefix("--settings=") && $0.contains("mcp__cc__Bash") }), "Bash 请求审批")
        print("PASS 1 — launch configuration")

        var lines = LineReader()
        let a = try lines.feed(Data([0xE4, 0xBD]))
        let b = try lines.feed(Data([0xA0, 0x0A, 0x41, 0x0A, 0x42]))
        try require(a.isEmpty && b.map { String(decoding: $0, as: UTF8.self) } == ["你", "A"], "UTF-8 分段合并")
        try require(lines.finish() == Data([0x42]), "处理无换行尾部")
        try require((try? lines.feed(Data(repeating: 65, count: maxFrameBytes + 1))) == nil, "拒绝超长帧")
        print("PASS 2 — framing and capacity")

        var p = SessionProtocol()
        try require(p.prompt("等初始化") == nil, "未初始化时不能发送")
        _ = p.receive(["type": "control_response", "response": ["request_id": "desktop-init", "subtype": "success"]])
        try require(p.ready, "初始化")
        try require(p.prompt("查看项目") != nil, "发送用户消息")
        try require(p.prompt("重入") == nil, "单轮并发保护")
        let preview = p.receive(request("a"))
        try require(preview.contains { if case .approval(let a) = $0 { return a.detail.contains("pwd") }; return false }, "显示准确的请求")
        let allow = reply(p.decide("a", allow: true) ?? [])
        try require(allow?["behavior"] as? String == "allow" && allow?["updatedPermissions"] == nil, "只批准本次")
        try require(p.decide("a", allow: true) == nil && p.receive(request("a")).isEmpty, "不重复批准")
        print("PASS 3 — chat and one-time approval")

        _ = p.receive(request("b"))
        _ = p.receive(["type": "control_cancel_request", "request_id": "b"])
        try require(p.decide("b", allow: true) == nil, "取消后禁止批准")
        _ = p.receive(request("c"))
        let deny = reply(p.decide("c", allow: false) ?? [])
        try require(deny?["behavior"] as? String == "deny", "拒绝审批")
        try require(reply(p.receive(request("d", tool: "UnknownTool")))?["behavior"] as? String == "deny", "拒绝未知操作")
        _ = p.receive(request("e"))
        _ = p.close()
        try require(p.decide("e", allow: true) == nil, "断开后拒绝旧审批")
        print("PASS 4 — denied, withdrawn, and stale requests")

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        try checkChildRoundTrip(temp)
        print("PASS 5 — real subprocess round trip, allowed and denied writes")
    }
}

private final class Events {
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var queue: [ChildEvent] = []

    func push(_ event: ChildEvent) {
        lock.lock()
        queue.append(event)
        lock.unlock()
        ready.signal()
    }

    func next(deadline: DispatchTime) -> ChildEvent? {
        guard ready.wait(timeout: deadline) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return queue.removeFirst()
    }
}

func checkChildRoundTrip(_ temp: URL) throws {
    let binary = temp.appendingPathComponent("session-fixture")
    let script = #"""
    #!/bin/sh
    set -eu
    recv() { IFS= read -r line; }
    recv
    case "$line" in *desktop-init*initialize*|*initialize*desktop-init*) ;; *) exit 10 ;; esac
    printf '%s\n' '{"type":"control_response","response":{"request_id":"desktop-init","subtype":"success"}}'
    recv
    case "$line" in *test-turn*) ;; *) exit 11 ;; esac
    printf '%s\n' '{"type":"control_request","request_id":"a","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"approved.txt","content":"one"}}}'
    recv
    case "$line" in *'"behavior":"allow"'*'"updatedInput"'*) printf '%s' one > approved.txt ;; *) exit 12 ;; esac
    printf '%s\n' '{"type":"control_request","request_id":"b","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"denied.txt","content":"two"}}}'
    recv
    case "$line" in *'"behavior":"deny"'*) ;; *) printf '%s' two > denied.txt; exit 13 ;; esac
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"fixture done"}]}}' '{"type":"result","subtype":"success"}'
    """#
    try Data(script.utf8).write(to: binary)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    let inbox = Events()
    let child = try ChildProcess(executable: binary, project: temp, host: "fixture", doctor: false, deliver: inbox.push)
    defer { child.terminate() }
    child.send(SessionProtocol.initialize())
    var protocolState = SessionProtocol()
    var prompted = false
    var assistant = false
    var exit: Int32?
    let deadline = DispatchTime.now() + 5
    while exit == nil, let event = inbox.next(deadline: deadline) {
        switch event {
        case .exit(let code): exit = code
        case .failed(let error): throw DesktopError.input(error)
        case .lines(let lines, let diagnostic):
            guard !diagnostic else { continue }
            for line in lines {
                let frame = try JSONSerialization.jsonObject(with: line) as? Frame ?? [:]
                var effects = protocolState.receive(frame)
                if protocolState.ready && !prompted {
                    prompted = true
                    effects += protocolState.prompt("test-turn") ?? []
                }
                for effect in effects {
                    switch effect {
                    case .send(let frame): child.send(frame)
                    case .approval(let approval):
                        try require(!FileManager.default.fileExists(atPath: temp.appendingPathComponent("denied.txt").path), "拒绝前未写入")
                        for case let .send(frame) in protocolState.decide(approval.id, allow: approval.id == "a") ?? [] {
                            child.send(frame)
                        }
                    case .assistant(let text): assistant = text == "fixture done"
                    default: break
                    }
                }
            }
        }
    }
    try require(exit == 0 && assistant, "子进程对话协议往返")
    let written = try String(contentsOf: temp.appendingPathComponent("approved.txt"), encoding: .utf8)
    try require(written == "one" && !FileManager.default.fileExists(atPath: temp.appendingPathComponent("denied.txt").path), "审批只允许写入指定测试文件")
}
